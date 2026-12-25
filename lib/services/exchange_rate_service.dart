import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart';
import 'package:xml/xml.dart';

import '../core/currency.dart';
import '../data/database/app_database.dart';

/// Factory used to construct an [HttpClient] (injectable for unit testing).
typedef ExchangeRateHttpClientFactory = HttpClient Function();

/// Typed failure raised by [ExchangeRateService] for network, HTTP, XML, or
/// validation issues so callers can surface honest, localized messages.
class ExchangeRateException implements Exception {
  const ExchangeRateException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'ExchangeRateException($code): $message';
}

/// Parsed result of a TCMB `today.xml` bulletin for USD/TRY.
class ExchangeRateParseResult {
  const ExchangeRateParseResult({
    required this.baseCurrency,
    required this.quoteCurrency,
    required this.rateScaled10000,
    required this.buyingRateScaled10000,
    required this.sellingRateScaled10000,
    required this.banknoteSellingScaled10000,
    required this.rateType,
    required this.publishedDate,
    required this.fetchedAt,
    this.bulletinNo,
  });

  final String baseCurrency;
  final String quoteCurrency;
  final int rateScaled10000;
  final int? buyingRateScaled10000;
  final int? sellingRateScaled10000;
  final int? banknoteSellingScaled10000;
  final String rateType;
  final DateTime publishedDate;
  final DateTime fetchedAt;
  final String? bulletinNo;
}

/// Read-only presentation view of a persisted USD/TRY reference exchange rate.
///
/// [isCachedOffline] is always `true` when loaded from the local database so
/// cached reference rates are never misrepresented as live market quotes.
class ExchangeRateView {
  const ExchangeRateView({
    required this.id,
    this.baseCurrency = ExchangeRateService.baseCurrencyUsd,
    this.quoteCurrency = ExchangeRateService.quoteCurrencyTry,
    required this.rateScaled10000,
    this.buyingRateScaled10000,
    this.sellingRateScaled10000,
    required this.source,
    required this.rateType,
    required this.publishedDate,
    required this.fetchedAt,
    required this.isManualOverride,
    required this.isStale,
    this.stalenessReason,
    this.isCachedOffline = true,
    this.notes,
  });

  final int id;
  final String baseCurrency;
  final String quoteCurrency;
  final int rateScaled10000;
  final int? buyingRateScaled10000;
  final int? sellingRateScaled10000;
  final String source;
  final String rateType;
  final DateTime publishedDate;
  final DateTime fetchedAt;
  final bool isManualOverride;
  final bool isStale;
  final String? stalenessReason;
  final bool isCachedOffline;
  final String? notes;

  double get rate => rateScaled10000 / ExchangeRateService.rateScale;

  String get formattedRate =>
      ExchangeRateService.formatScaledRate(rateScaled10000);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ExchangeRateView &&
        other.id == id &&
        other.baseCurrency == baseCurrency &&
        other.quoteCurrency == quoteCurrency &&
        other.rateScaled10000 == rateScaled10000 &&
        other.buyingRateScaled10000 == buyingRateScaled10000 &&
        other.sellingRateScaled10000 == sellingRateScaled10000 &&
        other.source == source &&
        other.rateType == rateType &&
        other.publishedDate == publishedDate &&
        other.fetchedAt == fetchedAt &&
        other.isManualOverride == isManualOverride &&
        other.isStale == isStale &&
        other.stalenessReason == stalenessReason &&
        other.isCachedOffline == isCachedOffline &&
        other.notes == notes;
  }

  @override
  int get hashCode => Object.hash(
    id,
    baseCurrency,
    quoteCurrency,
    rateScaled10000,
    buyingRateScaled10000,
    sellingRateScaled10000,
    source,
    rateType,
    publishedDate,
    fetchedAt,
    isManualOverride,
    isStale,
    stalenessReason,
    isCachedOffline,
    notes,
  );

  @override
  String toString() =>
      'ExchangeRateView($baseCurrency/$quoteCurrency=$formattedRate, '
      'source=$source, stale=$isStale, cached=$isCachedOffline)';
}

/// Strictly informational USD-equivalent asset summary.
///
/// Original TRY and USD balances remain untouched; this object is computed
/// purely in memory from the provided [CurrencyTotals] and [ExchangeRateView].
class InformationalAssetsSummary {
  const InformationalAssetsSummary({
    required this.tryBalanceMinor,
    required this.usdBalanceMinor,
    required this.convertedTryInUsdMinor,
    required this.combinedTotalUsdMinor,
    required this.rateView,
  }) : isInformationalOnly = true;

  final int tryBalanceMinor;
  final int usdBalanceMinor;
  final int convertedTryInUsdMinor;
  final int combinedTotalUsdMinor;
  final ExchangeRateView rateView;
  final bool isInformationalOnly;
}

/// Offline-first TRY/USD reference exchange-rate engine backed by Drift.
///
/// * Never fetches network rates automatically on startup.
/// * All monetary conversions use exact scaled integer arithmetic
///   ([rateScale] = `10000`) with symmetric half-up rounding (zero float drift).
/// * Conversions are strictly informational and NEVER modify account balances
///   or historical transactions.
class ExchangeRateService {
  ExchangeRateService(this._db, {this.httpClientFactory});

  final AppDatabase _db;
  final ExchangeRateHttpClientFactory? httpClientFactory;

  static const int rateScale = 10000;
  static const String baseCurrencyUsd = 'USD';
  static const String quoteCurrencyTry = 'TRY';
  static const String sourceTcmb = 'tcmb';
  static const String sourceManual = 'manual';
  static const String rateTypeForexSelling = 'reference_forex_selling';
  static const String rateTypeForexBuying = 'reference_forex_buying';
  static const String rateTypeEffectiveSelling = 'reference_effective_selling';
  static const String rateTypeManualOverride = 'manual_override';
  static const String tcmbTodayUrl = 'https://www.tcmb.gov.tr/kurlar/today.xml';

  static const Duration tcmbFetchedStaleThreshold = Duration(hours: 24);
  static const Duration tcmbPublishedStaleThreshold = Duration(days: 3);
  static const Duration manualPublishedStaleThreshold = Duration(days: 7);

  static const int _maxResponseBytes = 2 * 1024 * 1024;
  static final BigInt _scaleBig = BigInt.from(rateScale);
  static final BigInt _twoBig = BigInt.from(2);

  // ---------------------------------------------------------------------------
  // Exact scaled integer arithmetic helpers
  // ---------------------------------------------------------------------------

  /// Converts [tryMinor] (kuruş) to USD minor units (cents) using exact integer
  /// arithmetic: `tryMinor * 10000 / rateScaled10000`, rounded half-up
  /// (symmetric half-away-from-zero for negative balances).
  static int convertTryToUsdMinor(int tryMinor, int rateScaled10000) {
    if (rateScaled10000 <= 0) {
      throw ArgumentError.value(
        rateScaled10000,
        'rateScaled10000',
        'Exchange rate must be strictly positive',
      );
    }
    if (tryMinor == 0) return 0;
    final numerator = BigInt.from(tryMinor) * _scaleBig;
    final denominator = BigInt.from(rateScaled10000);
    return _divRoundHalfUp(numerator, denominator).toInt();
  }

  /// Converts [usdMinor] (cents) to TRY minor units (kuruş) using exact integer
  /// arithmetic: `usdMinor * rateScaled10000 / 10000`, rounded half-up
  /// (symmetric half-away-from-zero for negative balances).
  static int convertUsdToTryMinor(int usdMinor, int rateScaled10000) {
    if (rateScaled10000 <= 0) {
      throw ArgumentError.value(
        rateScaled10000,
        'rateScaled10000',
        'Exchange rate must be strictly positive',
      );
    }
    if (usdMinor == 0) return 0;
    final numerator = BigInt.from(usdMinor) * BigInt.from(rateScaled10000);
    return _divRoundHalfUp(numerator, _scaleBig).toInt();
  }

  /// Parses a positive decimal exchange rate string (e.g. `'35.4250'`,
  /// `'35,4250'`, `'35.425'`, `'1,234.5678'`) into an exact integer scaled by
  /// [rateScale] (`10000`), rounding beyond 4 decimal places half-up.
  ///
  /// Throws [FormatException] when the input is empty, invalid, or non-positive.
  static int parseRateToScaled10000(String raw) {
    var input = _normalizeDigits(raw.trim());
    if (input.isEmpty) {
      throw const FormatException('Exchange rate cannot be empty');
    }

    // Strip optional currency labels and whitespace.
    input = input
        .replaceAll('₺', '')
        .replaceAll(r'$', '')
        .replaceAll(
          RegExp(r'\b(TRY|TL|USD|/\s*USD)\b', caseSensitive: false),
          '',
        )
        .replaceAll('/', '')
        .replaceAll(RegExp(r'\s+'), '')
        .trim();

    if (input.isEmpty) {
      throw const FormatException('Exchange rate cannot be empty');
    }
    if (input.startsWith('-')) {
      throw FormatException('Exchange rate must be positive: "$raw"');
    }
    if (input.startsWith('+')) {
      input = input.substring(1);
    }
    if (input.isEmpty || !RegExp(r'^[0-9.,]+$').hasMatch(input)) {
      throw FormatException('Invalid exchange rate format: "$raw"');
    }

    final lastDot = input.lastIndexOf('.');
    final lastComma = input.lastIndexOf(',');
    String normalized;

    if (lastDot >= 0 && lastComma >= 0) {
      // Both separators present: rightmost one is the decimal separator.
      if (lastComma > lastDot) {
        normalized = input.replaceAll('.', '').replaceAll(',', '.');
      } else {
        normalized = input.replaceAll(',', '');
      }
    } else if (lastComma >= 0) {
      final count = ','.allMatches(input).length;
      if (count == 1) {
        normalized = input.replaceAll(',', '.');
      } else {
        // Multiple commas are treated as thousands separators.
        normalized = input.replaceAll(',', '');
      }
    } else if (lastDot >= 0) {
      final count = '.'.allMatches(input).length;
      if (count == 1) {
        normalized = input;
      } else {
        // Multiple dots are treated as thousands separators.
        normalized = input.replaceAll('.', '');
      }
    } else {
      normalized = input;
    }

    final parts = normalized.split('.');
    if (parts.length > 2) {
      throw FormatException('Invalid exchange rate format: "$raw"');
    }

    final wholeStr = parts[0].isEmpty ? '0' : parts[0];
    if (!RegExp(r'^[0-9]+$').hasMatch(wholeStr)) {
      throw FormatException('Invalid exchange rate format: "$raw"');
    }

    final whole = BigInt.parse(wholeStr);
    var scaled = whole * _scaleBig;

    if (parts.length == 2 && parts[1].isNotEmpty) {
      final fracStr = parts[1];
      if (!RegExp(r'^[0-9]+$').hasMatch(fracStr)) {
        throw FormatException('Invalid exchange rate format: "$raw"');
      }
      if (fracStr.length <= 4) {
        scaled += BigInt.parse(fracStr.padRight(4, '0'));
      } else {
        final base = BigInt.parse(fracStr.substring(0, 4));
        final roundDigit = int.parse(fracStr[4]);
        scaled += base + (roundDigit >= 5 ? BigInt.one : BigInt.zero);
      }
    }

    if (scaled <= BigInt.zero) {
      throw FormatException('Exchange rate must be greater than zero: "$raw"');
    }
    if (!scaled.isValidInt) {
      throw FormatException('Exchange rate exceeds supported range: "$raw"');
    }
    return scaled.toInt();
  }

  /// Formats [rateScaled10000] as a fixed 4-decimal string (e.g. `35.4250`).
  static String formatScaledRate(int rateScaled10000) {
    final isNegative = rateScaled10000 < 0;
    final abs = rateScaled10000.abs();
    final whole = abs ~/ rateScale;
    final frac = (abs % rateScale).toString().padLeft(4, '0');
    final sign = isNegative ? '-' : '';
    return '$sign$whole.$frac';
  }

  static BigInt _divRoundHalfUp(BigInt numerator, BigInt positiveDenominator) {
    final isNegative = numerator.isNegative;
    final absNum = numerator.abs();
    final quotient = absNum ~/ positiveDenominator;
    final remainder = absNum % positiveDenominator;
    final roundUp = (remainder * _twoBig) >= positiveDenominator;
    final absResult = roundUp ? quotient + BigInt.one : quotient;
    return isNegative ? -absResult : absResult;
  }

  static String _normalizeDigits(String input) {
    const arabicDigits = '٠١٢٣٤٥٦٧٨٩';
    const persianDigits = '۰۱۲۳۴۵۶۷۸۹';
    final buf = StringBuffer();
    for (final rune in input.runes) {
      final ch = String.fromCharCode(rune);
      final ai = arabicDigits.indexOf(ch);
      final pi = persianDigits.indexOf(ch);
      if (ai >= 0) {
        buf.write(ai);
      } else if (pi >= 0) {
        buf.write(pi);
      } else if (ch == '٫') {
        buf.write('.');
      } else if (ch == '٬') {
        buf.write(',');
      } else {
        buf.write(ch);
      }
    }
    return buf.toString();
  }

  // ---------------------------------------------------------------------------
  // TCMB XML parsing
  // ---------------------------------------------------------------------------

  /// Parses TCMB `today.xml` for the USD/TRY reference rate.
  ///
  /// Defaults the active rate to `ForexSelling` (`reference_forex_selling`)
  /// while preserving `ForexBuying` and `BanknoteSelling`. Returns `null` when
  /// the XML is invalid or lacks usable USD/TRY rate information.
  static ExchangeRateParseResult? parseTcmbTodayXml(
    String xmlText, {
    DateTime? fetchedAt,
  }) {
    if (xmlText.trim().isEmpty) return null;

    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(xmlText);
    } on XmlException {
      return null;
    }

    XmlElement? root;
    if (doc.rootElement.name.local == 'Tarih_Date') {
      root = doc.rootElement;
    } else {
      for (final el in doc.findAllElements('Tarih_Date')) {
        root = el;
        break;
      }
    }
    if (root == null) return null;

    final publishedDate = _parseTcmbDate(
      tarihAttr: root.getAttribute('Tarih'),
      dateAttr: root.getAttribute('Date'),
    );
    if (publishedDate == null) return null;

    XmlElement? usdEl;
    for (final el in root.findAllElements('Currency')) {
      final code =
          (el.getAttribute('CurrencyCode') ?? el.getAttribute('Kod') ?? '')
              .trim()
              .toUpperCase();
      if (code == baseCurrencyUsd) {
        usdEl = el;
        break;
      }
    }
    if (usdEl == null) return null;

    final unitText = _childText(usdEl, 'Unit');
    final unit = (unitText == null || unitText.isEmpty)
        ? 1
        : int.tryParse(unitText);
    if (unit == null || unit <= 0) return null;

    final forexBuying = _tryParseRateWithUnit(
      _childText(usdEl, 'ForexBuying'),
      unit,
    );
    final forexSelling = _tryParseRateWithUnit(
      _childText(usdEl, 'ForexSelling'),
      unit,
    );
    final banknoteSelling = _tryParseRateWithUnit(
      _childText(usdEl, 'BanknoteSelling'),
      unit,
    );

    final int activeRate;
    final String activeRateType;
    if (forexSelling != null) {
      activeRate = forexSelling;
      activeRateType = rateTypeForexSelling;
    } else if (banknoteSelling != null) {
      activeRate = banknoteSelling;
      activeRateType = rateTypeEffectiveSelling;
    } else if (forexBuying != null) {
      activeRate = forexBuying;
      activeRateType = rateTypeForexBuying;
    } else {
      return null;
    }

    final bulletinRaw = root.getAttribute('Bulten_No')?.trim();

    return ExchangeRateParseResult(
      baseCurrency: baseCurrencyUsd,
      quoteCurrency: quoteCurrencyTry,
      rateScaled10000: activeRate,
      buyingRateScaled10000: forexBuying,
      sellingRateScaled10000: forexSelling,
      banknoteSellingScaled10000: banknoteSelling,
      rateType: activeRateType,
      publishedDate: publishedDate,
      fetchedAt: fetchedAt ?? DateTime.now(),
      bulletinNo: (bulletinRaw == null || bulletinRaw.isEmpty)
          ? null
          : bulletinRaw,
    );
  }

  static String? _childText(XmlElement parent, String tagName) {
    for (final child in parent.childElements) {
      if (child.name.local == tagName) {
        return child.innerText.trim();
      }
    }
    return null;
  }

  static int? _tryParseRateWithUnit(String? raw, int unit) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final parsed = parseRateToScaled10000(raw);
      if (unit == 1) return parsed;
      final adjusted = _divRoundHalfUp(BigInt.from(parsed), BigInt.from(unit));
      if (adjusted <= BigInt.zero || !adjusted.isValidInt) return null;
      return adjusted.toInt();
    } on FormatException {
      return null;
    }
  }

  static String _decodeTcmbBytes(Uint8List bytes) {
    try {
      return utf8.decode(bytes);
    } on FormatException {
      return latin1.decode(bytes);
    }
  }

  static DateTime? _parseTcmbDate({String? tarihAttr, String? dateAttr}) {
    // Primary: Tarih="dd.MM.yyyy"
    if (tarihAttr != null && tarihAttr.trim().isNotEmpty) {
      final match = RegExp(
        r'^(\d{1,2})\.(\d{1,2})\.(\d{4})$',
      ).firstMatch(tarihAttr.trim());
      if (match != null) {
        final day = int.parse(match.group(1)!);
        final month = int.parse(match.group(2)!);
        final year = int.parse(match.group(3)!);
        final candidate = DateTime(year, month, day);
        if (candidate.year == year &&
            candidate.month == month &&
            candidate.day == day) {
          return candidate;
        }
      }
    }
    // Fallback: Date="MM/dd/yyyy"
    if (dateAttr != null && dateAttr.trim().isNotEmpty) {
      final match = RegExp(
        r'^(\d{1,2})/(\d{1,2})/(\d{4})$',
      ).firstMatch(dateAttr.trim());
      if (match != null) {
        final month = int.parse(match.group(1)!);
        final day = int.parse(match.group(2)!);
        final year = int.parse(match.group(3)!);
        final candidate = DateTime(year, month, day);
        if (candidate.year == year &&
            candidate.month == month &&
            candidate.day == day) {
          return candidate;
        }
      }
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // Network fetch & local cache persistence (explicit user action only)
  // ---------------------------------------------------------------------------

  /// Explicitly fetches the latest USD/TRY bulletin from TCMB over HTTPS,
  /// parses it, persists it in `exchange_rates` (preserving full history),
  /// and returns the cached [ExchangeRateView].
  ///
  /// Never invoked automatically on app startup.
  Future<ExchangeRateView> fetchAndCacheTcmbRate({
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final client = httpClientFactory?.call() ?? HttpClient();
    client.connectionTimeout = timeout;

    final String xmlText;
    try {
      final uri = Uri.parse(tcmbTodayUrl);
      final request = await client.getUrl(uri).timeout(timeout);
      request.headers.set(
        HttpHeaders.acceptHeader,
        'application/xml, text/xml',
      );
      final response = await request.close().timeout(timeout);

      if (response.statusCode != HttpStatus.ok) {
        throw ExchangeRateException(
          'http_error',
          'TCMB returned HTTP ${response.statusCode}',
        );
      }

      final bytesBuilder = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(timeout)) {
        if (bytesBuilder.length + chunk.length > _maxResponseBytes) {
          throw const ExchangeRateException(
            'response_too_large',
            'TCMB response exceeded maximum allowed size',
          );
        }
        bytesBuilder.add(chunk);
      }

      final bytes = bytesBuilder.takeBytes();
      xmlText = _decodeTcmbBytes(bytes);
    } on ExchangeRateException {
      rethrow;
    } on TimeoutException {
      throw const ExchangeRateException(
        'timeout',
        'Timed out while fetching TCMB exchange rate',
      );
    } on SocketException catch (e) {
      throw ExchangeRateException(
        'network_error',
        'Network error while fetching TCMB exchange rate: ${e.message}',
      );
    } on HttpException catch (e) {
      throw ExchangeRateException(
        'http_error',
        'HTTP error while fetching TCMB exchange rate: ${e.message}',
      );
    } on HandshakeException catch (e) {
      throw ExchangeRateException(
        'tls_error',
        'TLS error while fetching TCMB exchange rate: ${e.message}',
      );
    } finally {
      client.close(force: true);
    }

    final now = DateTime.now();
    final parsed = parseTcmbTodayXml(xmlText, fetchedAt: now);
    if (parsed == null) {
      throw const ExchangeRateException(
        'parse_error',
        'Failed to parse USD/TRY rate from TCMB XML bulletin',
      );
    }

    final notesParts = <String>[];
    if (parsed.bulletinNo != null) {
      notesParts.add('Bulten: ${parsed.bulletinNo}');
    }
    if (parsed.banknoteSellingScaled10000 != null) {
      notesParts.add(
        'BanknoteSelling: ${formatScaledRate(parsed.banknoteSellingScaled10000!)}',
      );
    }
    final notes = notesParts.isEmpty ? null : notesParts.join(' | ');

    final inserted = await _persistActiveRate(
      ExchangeRatesCompanion.insert(
        baseCurrency: const Value(baseCurrencyUsd),
        quoteCurrency: const Value(quoteCurrencyTry),
        rateScaled10000: parsed.rateScaled10000,
        buyingRateScaled10000: Value(parsed.buyingRateScaled10000),
        sellingRateScaled10000: Value(parsed.sellingRateScaled10000),
        source: const Value(sourceTcmb),
        rateType: Value(parsed.rateType),
        publishedDate: parsed.publishedDate,
        fetchedAt: parsed.fetchedAt,
        isManualOverride: const Value(false),
        isActive: const Value(true),
        notes: Value(notes),
      ),
    );

    return _toView(inserted, now: now);
  }

  /// Stores a validated manual USD/TRY override rate as the active reference
  /// rate while preserving all prior history.
  Future<ExchangeRateView> setManualRate({
    required int rateScaled10000,
    required DateTime publishedDate,
    String sourceLabel = sourceManual,
    String? notes,
  }) async {
    if (rateScaled10000 <= 0) {
      throw ArgumentError.value(
        rateScaled10000,
        'rateScaled10000',
        'Manual exchange rate must be strictly positive',
      );
    }

    final normalizedLabel = sourceLabel.trim();
    final trimmedNotes = notes?.trim();
    String? combinedNotes;
    if (normalizedLabel.isNotEmpty &&
        normalizedLabel.toLowerCase() != sourceManual) {
      combinedNotes = (trimmedNotes == null || trimmedNotes.isEmpty)
          ? 'source_label: $normalizedLabel'
          : 'source_label: $normalizedLabel | $trimmedNotes';
    } else if (trimmedNotes != null && trimmedNotes.isNotEmpty) {
      combinedNotes = trimmedNotes;
    }

    final now = DateTime.now();
    final inserted = await _persistActiveRate(
      ExchangeRatesCompanion.insert(
        baseCurrency: const Value(baseCurrencyUsd),
        quoteCurrency: const Value(quoteCurrencyTry),
        rateScaled10000: rateScaled10000,
        buyingRateScaled10000: const Value(null),
        sellingRateScaled10000: const Value(null),
        source: const Value(sourceManual),
        rateType: const Value(rateTypeManualOverride),
        publishedDate: publishedDate,
        fetchedAt: now,
        isManualOverride: const Value(true),
        isActive: const Value(true),
        notes: Value(combinedNotes),
      ),
    );

    return _toView(inserted, now: now);
  }

  Future<ExchangeRate> _persistActiveRate(ExchangeRatesCompanion companion) {
    return _db.transaction(() async {
      await (_db.update(_db.exchangeRates)..where(
            (t) =>
                t.baseCurrency.equals(baseCurrencyUsd) &
                t.quoteCurrency.equals(quoteCurrencyTry) &
                t.isActive.equals(true),
          ))
          .write(const ExchangeRatesCompanion(isActive: Value(false)));

      return _db.into(_db.exchangeRates).insertReturning(companion);
    });
  }

  // ---------------------------------------------------------------------------
  // Queries & streams
  // ---------------------------------------------------------------------------

  /// Returns the latest active cached USD/TRY rate with honest staleness flags,
  /// or `null` if no rate has been cached or entered manually yet.
  Future<ExchangeRateView?> getActiveRate({DateTime? nowOverride}) async {
    final row = await _activeRateQuery().getSingleOrNull();
    if (row == null) return null;
    return _toView(row, now: nowOverride ?? DateTime.now());
  }

  /// Watches the latest active cached USD/TRY rate.
  Stream<ExchangeRateView?> watchActiveRate() {
    return _activeRateQuery().watch().map((rows) {
      if (rows.isEmpty) return null;
      return _toView(rows.first, now: DateTime.now());
    });
  }

  /// Returns persisted USD/TRY rate history (newest first).
  Future<List<ExchangeRate>> getRateHistory({int limit = 30}) {
    final safeLimit = limit <= 0 ? 1 : limit;
    return (_db.select(_db.exchangeRates)
          ..where(
            (t) =>
                t.baseCurrency.equals(baseCurrencyUsd) &
                t.quoteCurrency.equals(quoteCurrencyTry),
          )
          ..orderBy([
            (t) =>
                OrderingTerm(expression: t.fetchedAt, mode: OrderingMode.desc),
            (t) => OrderingTerm(expression: t.id, mode: OrderingMode.desc),
          ])
          ..limit(safeLimit))
        .get();
  }

  SimpleSelectStatement<$ExchangeRatesTable, ExchangeRate> _activeRateQuery() {
    return _db.select(_db.exchangeRates)
      ..where(
        (t) =>
            t.baseCurrency.equals(baseCurrencyUsd) &
            t.quoteCurrency.equals(quoteCurrencyTry) &
            t.isActive.equals(true),
      )
      ..orderBy([
        (t) => OrderingTerm(expression: t.fetchedAt, mode: OrderingMode.desc),
        (t) => OrderingTerm(expression: t.id, mode: OrderingMode.desc),
      ])
      ..limit(1);
  }

  // ---------------------------------------------------------------------------
  // Staleness evaluation & informational conversion
  // ---------------------------------------------------------------------------

  static ({bool isStale, String? reason}) evaluateStaleness(
    ExchangeRate row, {
    required DateTime now,
  }) {
    if (row.source == sourceTcmb) {
      final fetchTooOld =
          now.difference(row.fetchedAt) > tcmbFetchedStaleThreshold;
      final publishTooOld =
          now.difference(row.publishedDate) > tcmbPublishedStaleThreshold;
      if (fetchTooOld && publishTooOld) {
        return (
          isStale: true,
          reason: 'fetched_over_24h_and_published_over_3d',
        );
      }
      if (fetchTooOld) {
        return (isStale: true, reason: 'fetched_over_24h');
      }
      if (publishTooOld) {
        return (isStale: true, reason: 'published_over_3d');
      }
      return (isStale: false, reason: null);
    }

    // Manual override rates become stale when publishedDate is older than 7 days.
    if (now.difference(row.publishedDate) > manualPublishedStaleThreshold) {
      return (isStale: true, reason: 'manual_older_than_7d');
    }
    return (isStale: false, reason: null);
  }

  ExchangeRateView _toView(ExchangeRate row, {required DateTime now}) {
    final staleness = evaluateStaleness(row, now: now);
    return ExchangeRateView(
      id: row.id,
      baseCurrency: row.baseCurrency,
      quoteCurrency: row.quoteCurrency,
      rateScaled10000: row.rateScaled10000,
      buyingRateScaled10000: row.buyingRateScaled10000,
      sellingRateScaled10000: row.sellingRateScaled10000,
      source: row.source,
      rateType: row.rateType,
      publishedDate: row.publishedDate,
      fetchedAt: row.fetchedAt,
      isManualOverride: row.isManualOverride,
      isStale: staleness.isStale,
      stalenessReason: staleness.reason,
      isCachedOffline: true,
      notes: row.notes,
    );
  }

  /// Computes a strictly informational USD-equivalent asset summary without
  /// modifying any account balance, transaction, or database record.
  InformationalAssetsSummary computeInformationalAssetsInUsd({
    required CurrencyTotals totals,
    required ExchangeRateView rateView,
  }) {
    final convertedTryInUsdMinor = convertTryToUsdMinor(
      totals.tryMinor,
      rateView.rateScaled10000,
    );
    return InformationalAssetsSummary(
      tryBalanceMinor: totals.tryMinor,
      usdBalanceMinor: totals.usdMinor,
      convertedTryInUsdMinor: convertedTryInUsdMinor,
      combinedTotalUsdMinor: totals.usdMinor + convertedTryInUsdMinor,
      rateView: rateView,
    );
  }
}
