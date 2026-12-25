import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../currency.dart';

class ParsedBankMessage {
  const ParsedBankMessage({
    required this.suggestedDirection,
    required this.amountMinor,
    required this.currency,
    required this.snippet,
    required this.contentHash,
    required this.isConfident,
  });

  /// One of: 'income', 'expense', 'unknown'.
  final String suggestedDirection;

  /// Parsed minor units only when the message format is unambiguous.
  final int? amountMinor;

  /// Parsed currency only when explicitly recognized as TRY or USD.
  final CurrencyCode? currency;

  /// Sanitized, truncated summary snippet (avoids retaining full raw SMS body).
  final String snippet;

  /// Deterministic SHA-256 hash used to deduplicate repeated notifications/SMS.
  final String contentHash;

  /// True only when amount, currency, and direction are all unambiguously detected.
  final bool isConfident;
}

/// Local-only parser for Turkish & Arabic banking SMS and notification texts.
///
/// Privacy rule: never retains full raw message bodies unnecessarily; creates a
/// short sanitized snippet (masking long digit sequences like card/IBAN numbers).
class BankMessageParser {
  BankMessageParser._();

  static final RegExp _otpRegex = RegExp(
    r'\b(otp|sifre|dogrulama|onay kodu)\b|(?:şifre|doğrulama|tek kullanımlık|رمز|تحقق|كلمة مرور)',
    caseSensitive: false,
  );

  static final RegExp _amountWithCurrencyRegex = RegExp(
    r'(?:(₺|\$|TRY|TL|USD)\s*([0-9][0-9.,]*))|([0-9][0-9.,]*)\s*(₺|\$|TRY|TL|USD)\b',
    caseSensitive: false,
  );

  static final RegExp _longNumberRegex = RegExp(r'\b\d{6,}\b');
  static final RegExp _ibanRegex = RegExp(
    r'\bTR\d{2}[\s\d]{10,30}\b',
    caseSensitive: false,
  );

  static final List<String> _incomeKeywords = [
    'gelen',
    'yatırıldı',
    'yatirildi',
    'hesabınıza',
    'hesabiniza',
    'tahsilat',
    'iade',
    'alacak',
    'maaş',
    'maas',
    'إيداع',
    'تحويل وارد',
    'تم إضافة',
    'راتب',
    'استلام',
    'credited',
    'received',
    'deposit',
  ];

  static final List<String> _expenseKeywords = [
    'harcama',
    'çekildi',
    'cekildi',
    'giden',
    'ödeme',
    'odeme',
    'alışveriş',
    'alisveris',
    'kesildi',
    'borç',
    'fatura',
    'para çekme',
    'eft çıkışı',
    'havale çıkışı',
    'سحب',
    'شراء',
    'دفع',
    'خصم',
    'مشتريات',
    'حوالتك الصادرة',
    'debited',
    'spent',
    'purchase',
    'payment',
    'withdrawn',
  ];

  static ParsedBankMessage? parse({
    required String sender,
    required String rawText,
    required DateTime receivedAt,
  }) {
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) return null;

    // Skip OTP / verification messages entirely for privacy & noise reduction.
    if (_otpRegex.hasMatch(trimmed)) {
      return null;
    }

    final lower = trimmed.toLowerCase();

    // Extract amount + currency candidates, avoiding balance ("bakiye") values when possible.
    int? parsedAmount;
    CurrencyCode? parsedCurrency;
    final matches = _amountWithCurrencyRegex.allMatches(trimmed).toList();

    final nonBalanceMatches = <RegExpMatch>[];
    for (final m in matches) {
      final start = (m.start - 18).clamp(0, trimmed.length);
      final before = lower.substring(start, m.start);
      final isBalance =
          before.contains('bakiye') ||
          before.contains('limit') ||
          before.contains('الرصيد') ||
          before.contains('balance');
      if (!isBalance) {
        nonBalanceMatches.add(m);
      }
    }

    final chosenList = nonBalanceMatches.isNotEmpty
        ? nonBalanceMatches
        : matches;
    if (chosenList.length == 1) {
      final match = chosenList.first;
      final currencyToken = match.group(1) ?? match.group(4);
      final numberToken = match.group(2) ?? match.group(3);
      if (currencyToken != null && numberToken != null) {
        parsedCurrency = CurrencyCode.tryParse(currencyToken);
        final minor = MoneyFormatter.parseToMinor(numberToken);
        if (minor != null && minor > 0) {
          parsedAmount = minor;
        }
      }
    } else if (chosenList.length > 1) {
      // Multiple ambiguous amounts: do not guess.
      parsedAmount = null;
      parsedCurrency = null;
    }

    // Detect direction.
    final hasIncome = _incomeKeywords.any(lower.contains);
    final hasExpense = _expenseKeywords.any(lower.contains);

    String direction = 'unknown';
    if (hasIncome && !hasExpense) {
      direction = 'income';
    } else if (hasExpense && !hasIncome) {
      direction = 'expense';
    } else if (hasIncome && hasExpense) {
      // Turkish "hesabınızdan ... gönderildi/ödeme" vs "hesabınıza ... geldi"
      if (lower.contains('hesabınıza') ||
          lower.contains('hesabiniza') ||
          lower.contains('gelen')) {
        direction = 'income';
      } else if (lower.contains('hesabınızdan') ||
          lower.contains('hesabinizdan') ||
          lower.contains('harcama')) {
        direction = 'expense';
      }
    }

    final snippet = _sanitizeSnippet(trimmed);
    final contentHash = computeContentHash(
      sender: sender,
      normalizedText: _normalizeForHash(trimmed),
      receivedAt: receivedAt,
    );

    final isConfident =
        parsedAmount != null &&
        parsedCurrency != null &&
        direction != 'unknown';

    return ParsedBankMessage(
      suggestedDirection: direction,
      amountMinor: parsedAmount,
      currency: parsedCurrency,
      snippet: snippet,
      contentHash: contentHash,
      isConfident: isConfident,
    );
  }

  static String computeContentHash({
    required String sender,
    required String normalizedText,
    required DateTime receivedAt,
  }) {
    // 5-minute deduplication bucket to catch duplicate OS callbacks / retries.
    final bucket = receivedAt.toUtc().millisecondsSinceEpoch ~/ (5 * 60 * 1000);
    final payload = '${sender.trim().toLowerCase()}|$normalizedText|$bucket';
    return sha256.convert(utf8.encode(payload)).toString();
  }

  static String _normalizeForHash(String text) {
    return text.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static String _sanitizeSnippet(String text) {
    var clean = text
        .replaceAll(_ibanRegex, 'TR****')
        .replaceAll(_longNumberRegex, '****')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (clean.length > 110) {
      clean = '${clean.substring(0, 107)}...';
    }
    return clean;
  }
}
