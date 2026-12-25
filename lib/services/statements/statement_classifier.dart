import '../../core/statements/statement_models.dart';

/// Output of classifying a single staged statement row.
class StatementClassificationResult {
  const StatementClassificationResult({
    required this.classification,
    this.isReversalOrCancelled = false,
    this.isUncertain = false,
    this.uncertaintyReason,
    this.matchedRule,
  });

  final StatementClassification classification;
  final bool isReversalOrCancelled;
  final bool isUncertain;
  final String? uncertaintyReason;
  final String? matchedRule;
}

/// Pure, deterministic Turkish/English/Arabic statement row classifier.
///
/// Supports all 14 [StatementClassification] values without mutating any
/// database state or inferring debt repayments from plain transfers.
class StatementClassifier {
  const StatementClassifier();

  static const List<String> _reversalKeywords = [
    'iade islem',
    'ters kayit',
    'iptal',
    'reversal',
    'cancelled',
    'canceled',
    'void',
    'ملغي',
    'ملغاة',
    'عكس',
  ];

  static const List<String> _refundKeywords = [
    'geri odeme',
    'refund',
    'iade',
    'استرداد',
  ];

  static const List<String> _bankFeeKeywords = [
    'havale ucreti',
    'eft ucreti',
    'fast ucreti',
    'mesaj ucreti',
    'bildirim ucreti',
    'sms ucreti',
    'iletim ucreti',
    'hesap isletim',
    'kart ucreti',
    'komisyon',
    'bsmv',
    'kkdf',
    'masraf',
    'vergi',
    'commission',
    'bank fee',
    'service fee',
    'fee',
    'عمولة',
    'رسوم',
  ];

  static const List<String> _interestKeywords = [
    'kar payi',
    'faiz',
    'interest',
    'فائدة',
  ];

  static const List<String> _cashWithdrawalKeywords = [
    'atm para cekme',
    'para cekme',
    'cash withdrawal',
    'atm withdrawal',
    'سحب نقدي',
  ];

  static const List<String> _cashDepositKeywords = [
    'atm para yatirma',
    'para yatirma',
    'cash deposit',
    'atm deposit',
    'ايداع نقدي',
  ];

  static const List<String> _subscriptionKeywords = [
    'netflix',
    'spotify',
    'youtube',
    'icloud',
    'apple.com',
    'google one',
    'google play',
    'amazon prime',
    'hosting',
    'domain',
    'cloudflare',
    'github',
    'adobe',
    'openai',
    'abonelik',
    'اشتراك',
  ];

  static const List<String> _recurringIncomeKeywords = [
    'maas',
    'salary',
    'راتب',
  ];

  static const List<String> _recurringExpenseKeywords = [
    'turk telekom',
    'superonline',
    'su faturasi',
    'dogalgaz',
    'turknet',
    'turkcell',
    'vodafone',
    'elektrik',
    'igdas',
    'kira',
    'ايجار',
    'كهرباء',
    'انترنت',
  ];

  static const List<String> _debtRepaymentKeywords = [
    'kredi karti odeme',
    'kredi odeme',
    'taksit',
    'borc',
    'loan',
    'installment',
    'سداد دين',
    'قسط',
  ];

  static const List<String> _internalTransferKeywords = [
    'kendi hesap',
    'hesaplar arasi',
    'internal transfer',
    'virman',
    'تحويل بين حسابات',
  ];

  static const List<String> _externalTransferKeywords = [
    'havale',
    'eft',
    'fast',
    'iban',
    'transfer',
    'تحويل',
  ];

  /// Classifies a single row based on description, counterparty, direction,
  /// and optional user-owned account hints/numbers.
  StatementClassificationResult classify({
    required DateTime? transactionDate,
    required int? creditMinor,
    required int? debitMinor,
    required String description,
    String? counterparty,
    bool parserUncertain = false,
    String? parserUncertaintyReason,
    Iterable<String> ownAccountHints = const [],
  }) {
    final credit = creditMinor ?? 0;
    final debit = debitMinor ?? 0;

    // 1. Structural uncertainty checks come first.
    if (transactionDate == null) {
      return const StatementClassificationResult(
        classification: StatementClassification.unclassified,
        isUncertain: true,
        uncertaintyReason: 'Missing or unparseable transaction date.',
        matchedRule: 'missing_date',
      );
    }

    if (credit < 0 || debit < 0) {
      return const StatementClassificationResult(
        classification: StatementClassification.unclassified,
        isUncertain: true,
        uncertaintyReason:
            'Negative credit/debit amount requires manual review.',
        matchedRule: 'negative_amount',
      );
    }

    if (credit == 0 && debit == 0) {
      return const StatementClassificationResult(
        classification: StatementClassification.unclassified,
        isUncertain: true,
        uncertaintyReason: 'Both credit and debit amounts are missing or zero.',
        matchedRule: 'zero_amount',
      );
    }

    if (credit > 0 && debit > 0) {
      return const StatementClassificationResult(
        classification: StatementClassification.unclassified,
        isUncertain: true,
        uncertaintyReason: 'Both credit and debit amounts are positive.',
        matchedRule: 'ambiguous_both_sides',
      );
    }

    if (parserUncertain) {
      return StatementClassificationResult(
        classification: StatementClassification.unclassified,
        isUncertain: true,
        uncertaintyReason:
            parserUncertaintyReason ?? 'Row could not be parsed unambiguously.',
        matchedRule: 'parser_uncertain',
      );
    }

    final isCredit = credit > 0;
    final isDebit = debit > 0;

    final combinedRaw = [
      description,
      if (counterparty != null && counterparty.trim().isNotEmpty) counterparty,
    ].join(' ');
    final normalized = normalizeForMatch(combinedRaw);

    final isReversal = _containsAny(normalized, _reversalKeywords);

    // 2. Reversal/refund handling.
    if (_containsAny(normalized, _refundKeywords)) {
      return StatementClassificationResult(
        classification: StatementClassification.refund,
        isReversalOrCancelled: isReversal,
        matchedRule: isReversal ? 'reversal_refund' : 'refund',
      );
    }

    // 3. Explicit bank fees (debits only; precedes external transfer for "havale/eft ücreti").
    if (isDebit && _containsAny(normalized, _bankFeeKeywords)) {
      return StatementClassificationResult(
        classification: StatementClassification.bankFee,
        isReversalOrCancelled: isReversal,
        matchedRule: 'bank_fee',
      );
    }

    // 4. Interest / profit share.
    if (_containsAny(normalized, _interestKeywords)) {
      return StatementClassificationResult(
        classification: StatementClassification.interest,
        isReversalOrCancelled: isReversal,
        matchedRule: 'interest',
      );
    }

    // 5. ATM cash withdrawal (debit) / deposit (credit).
    if (isDebit && _containsAny(normalized, _cashWithdrawalKeywords)) {
      return StatementClassificationResult(
        classification: StatementClassification.cashWithdrawal,
        isReversalOrCancelled: isReversal,
        matchedRule: 'cash_withdrawal',
      );
    }
    if (isCredit && _containsAny(normalized, _cashDepositKeywords)) {
      return StatementClassificationResult(
        classification: StatementClassification.cashDeposit,
        isReversalOrCancelled: isReversal,
        matchedRule: 'cash_deposit',
      );
    }

    // 6. Explicit debt/installment repayment candidates ONLY (debits) — never from transfer alone.
    if (isDebit && _containsAny(normalized, _debtRepaymentKeywords)) {
      return StatementClassificationResult(
        classification: StatementClassification.debtRepaymentCandidate,
        isReversalOrCancelled: isReversal,
        matchedRule: 'debt_repayment_keyword',
      );
    }

    // 7. Internal transfer keywords or explicit match against user's own accounts.
    final matchesOwnAccount = _matchesOwnAccountHint(
      normalized,
      combinedRaw,
      ownAccountHints,
    );
    if (_containsAny(normalized, _internalTransferKeywords)) {
      return StatementClassificationResult(
        classification: StatementClassification.internalTransfer,
        isReversalOrCancelled: isReversal,
        matchedRule: 'internal_transfer_keyword',
      );
    }

    final isExternalTransferKeyword = _containsAny(
      normalized,
      _externalTransferKeywords,
    );
    if (isExternalTransferKeyword && matchesOwnAccount) {
      return StatementClassificationResult(
        classification: StatementClassification.internalTransfer,
        isReversalOrCancelled: isReversal,
        matchedRule: 'internal_transfer_own_account_hint',
      );
    }

    // 8. Subscriptions (debits).
    if (isDebit && _containsAny(normalized, _subscriptionKeywords)) {
      return StatementClassificationResult(
        classification: StatementClassification.subscriptionPayment,
        isReversalOrCancelled: isReversal,
        matchedRule: 'subscription_keyword',
      );
    }

    // 9. Salary / recurring income (credits).
    if (isCredit && _containsAny(normalized, _recurringIncomeKeywords)) {
      return StatementClassificationResult(
        classification: StatementClassification.recurringIncome,
        isReversalOrCancelled: isReversal,
        matchedRule: 'recurring_income_keyword',
      );
    }

    // 10. Rent / telecom / utilities (debits).
    if (isDebit && _containsAny(normalized, _recurringExpenseKeywords)) {
      return StatementClassificationResult(
        classification: StatementClassification.recurringExpense,
        isReversalOrCancelled: isReversal,
        matchedRule: 'recurring_expense_keyword',
      );
    }

    // 11. External transfers.
    if (isExternalTransferKeyword) {
      return StatementClassificationResult(
        classification: StatementClassification.externalTransfer,
        isReversalOrCancelled: isReversal,
        matchedRule: 'external_transfer_keyword',
      );
    }

    // 12. Fallback to simple credit/debit.
    if (isCredit) {
      return StatementClassificationResult(
        classification: StatementClassification.income,
        isReversalOrCancelled: isReversal,
        matchedRule: isReversal ? 'reversal_credit' : 'default_credit',
      );
    }

    return StatementClassificationResult(
      classification: StatementClassification.expense,
      isReversalOrCancelled: isReversal,
      matchedRule: isReversal ? 'reversal_debit' : 'default_debit',
    );
  }

  /// Convenience wrapper for a [ParsedStatementRow].
  StatementClassificationResult classifyParsedRow(
    ParsedStatementRow row, {
    Iterable<String> ownAccountHints = const [],
  }) {
    return classify(
      transactionDate: row.transactionDate,
      creditMinor: row.creditMinor,
      debitMinor: row.debitMinor,
      description: row.rawDescription,
      counterparty: row.counterparty,
      parserUncertain: row.isUncertain,
      parserUncertaintyReason: row.uncertaintyReason,
      ownAccountHints: ownAccountHints,
    );
  }

  /// Normalizes Turkish, Arabic, and English text for accent-insensitive
  /// keyword and similarity matching.
  static String normalizeForMatch(String input) {
    if (input.isEmpty) return '';
    var s = input
        .replaceAll('İ', 'i')
        .replaceAll('I', 'i')
        .replaceAll('ı', 'i')
        .toLowerCase()
        .replaceAll(
          '\u0307',
          '',
        ) // combining dot above after Turkish lowercasing
        .replaceAll('ğ', 'g')
        .replaceAll('ü', 'u')
        .replaceAll('ş', 's')
        .replaceAll('ö', 'o')
        .replaceAll('ç', 'c')
        .replaceAll('â', 'a')
        .replaceAll('î', 'i')
        .replaceAll('û', 'u')
        .replaceAll('أ', 'ا')
        .replaceAll('إ', 'ا')
        .replaceAll('آ', 'ا')
        .replaceAll('ى', 'ي')
        .replaceAll('ة', 'ه')
        .replaceAll(RegExp(r'[\u064B-\u065F]'), ''); // Arabic diacritics

    s = s.replaceAll(RegExp(r'[^a-z0-9\u0600-\u06FF.\s]+'), ' ');
    return s.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// Extracts digits only from an account identifier, IBAN, or masked string.
  static String extractDigits(String? raw) {
    if (raw == null || raw.isEmpty) return '';
    return raw.replaceAll(RegExp(r'[^0-9]'), '');
  }

  /// Returns the normalized last 4–6 significant digits for identity comparison.
  static String? normalizeTail(String? raw, {int maxLength = 6}) {
    final digits = extractDigits(raw);
    if (digits.length < 4) return null;
    if (digits.length <= maxLength) return digits;
    return digits.substring(digits.length - maxLength);
  }

  /// Normalizes a reference ID for exact case-insensitive comparison.
  static String normalizeReference(String? raw) {
    if (raw == null) return '';
    return raw.trim().toUpperCase().replaceAll(RegExp(r'\s+'), '');
  }

  bool _containsAny(String haystack, List<String> keywords) {
    for (final rawKeyword in keywords) {
      final keyword = normalizeForMatch(rawKeyword);
      if (keyword.isEmpty) continue;
      if (keyword.length <= 4 && RegExp(r'^[a-z0-9]+$').hasMatch(keyword)) {
        // Avoid accidental substring matches for short ASCII tokens like "fee", "fast", "eft", "kira", "void".
        if (RegExp(
          '(?:^|\\s)${RegExp.escape(keyword)}(?:\\s|\$)',
        ).hasMatch(haystack)) {
          return true;
        }
      } else if (haystack.contains(keyword)) {
        return true;
      }
    }
    return false;
  }

  bool _matchesOwnAccountHint(
    String normalizedHaystack,
    String rawCombined,
    Iterable<String> ownAccountHints,
  ) {
    final rawDigitsOnly = extractDigits(rawCombined);
    for (final hint in ownAccountHints) {
      final trimmed = hint.trim();
      if (trimmed.isEmpty) continue;

      final hintDigits = extractDigits(trimmed);
      if (hintDigits.length >= 4) {
        final tail4 = hintDigits.substring(hintDigits.length - 4);
        if (rawDigitsOnly.contains(tail4)) {
          return true;
        }
      }

      final normalizedHint = normalizeForMatch(trimmed);
      if (normalizedHint.length >= 5 &&
          normalizedHaystack.contains(normalizedHint)) {
        return true;
      }
    }
    return false;
  }
}
