import 'package:drift/drift.dart';

import '../core/currency.dart';
import '../core/errors/app_exception.dart';
import '../core/parsers/bank_message_parser.dart';
import '../data/database/app_database.dart';
import 'native_bridge_service.dart';

class BankSenderPreset {
  const BankSenderPreset({
    required this.sourceType,
    required this.senderName,
    required this.senderIdentifier,
  });

  final String sourceType;
  final String senderName;
  final String senderIdentifier;
}

class BankMonitoringService {
  BankMonitoringService(this._db, {NativeBridgeService? nativeBridge})
    : _nativeBridge = nativeBridge ?? NativeBridgeService();

  final AppDatabase _db;
  final NativeBridgeService _nativeBridge;

  static const String keySmsEnabled = 'sms_monitoring_enabled';
  static const String keyNotificationEnabled =
      'notification_monitoring_enabled';

  static const List<BankSenderPreset> presets = [
    BankSenderPreset(
      sourceType: 'sms',
      senderName: 'Ziraat Bankası SMS',
      senderIdentifier: 'ZIRAAT',
    ),
    BankSenderPreset(
      sourceType: 'notification',
      senderName: 'Ziraat Mobil',
      senderIdentifier: 'com.ziraat.ziraatmobil',
    ),
    BankSenderPreset(
      sourceType: 'sms',
      senderName: 'Yapı Kredi SMS',
      senderIdentifier: 'YAPIKREDI',
    ),
    BankSenderPreset(
      sourceType: 'notification',
      senderName: 'Yapı Kredi Mobile',
      senderIdentifier: 'com.ykb.android',
    ),
    BankSenderPreset(
      sourceType: 'sms',
      senderName: 'VakıfBank SMS',
      senderIdentifier: 'VAKIFBANK',
    ),
    BankSenderPreset(
      sourceType: 'notification',
      senderName: 'VakıfBank Mobil',
      senderIdentifier: 'com.vakifbank.mobile',
    ),
  ];

  // ---------------------------------------------------------------------------
  // Sender Rules & Presets
  // ---------------------------------------------------------------------------

  Future<void> seedDefaultPresetsIfEmpty() async {
    final existing = await _db.select(_db.monitoredBankSenders).get();
    if (existing.isNotEmpty) return;

    final now = DateTime.now();
    await _db.batch((b) {
      b.insertAll(
        _db.monitoredBankSenders,
        presets.map(
          (p) => MonitoredBankSendersCompanion.insert(
            sourceType: p.sourceType,
            senderName: p.senderName,
            senderIdentifier: p.senderIdentifier,
            isEnabled: const Value(false),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        ),
      );
    });
  }

  Stream<List<MonitoredBankSender>> watchSenders() {
    return (_db.select(_db.monitoredBankSenders)..orderBy([
          (s) => OrderingTerm.asc(s.sourceType),
          (s) => OrderingTerm.asc(s.senderName),
        ]))
        .watch();
  }

  Future<List<MonitoredBankSender>> getSenders() {
    return (_db.select(_db.monitoredBankSenders)..orderBy([
          (s) => OrderingTerm.asc(s.sourceType),
          (s) => OrderingTerm.asc(s.senderName),
        ]))
        .get();
  }

  Future<int> addSender({
    required String sourceType,
    required String senderName,
    required String senderIdentifier,
    int? bankId,
    int? accountId,
    bool isEnabled = false,
  }) async {
    if (sourceType != 'sms' && sourceType != 'notification') {
      throw ValidationException('Invalid source type: $sourceType');
    }
    if (senderName.trim().isEmpty || senderIdentifier.trim().isEmpty) {
      throw const ValidationException(
        'Sender name and identifier cannot be empty.',
      );
    }

    final now = DateTime.now();
    final id = await _db
        .into(_db.monitoredBankSenders)
        .insert(
          MonitoredBankSendersCompanion.insert(
            sourceType: sourceType,
            senderName: senderName.trim(),
            senderIdentifier: senderIdentifier.trim(),
            bankId: Value(bankId),
            accountId: Value(accountId),
            isEnabled: Value(isEnabled),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        );
    await syncConfigToNative();
    return id;
  }

  Future<void> updateSender({
    required int id,
    String? senderName,
    String? senderIdentifier,
    int? bankId,
    bool clearBankId = false,
    int? accountId,
    bool clearAccountId = false,
    bool? isEnabled,
  }) async {
    await (_db.update(
      _db.monitoredBankSenders,
    )..where((s) => s.id.equals(id))).write(
      MonitoredBankSendersCompanion(
        senderName: senderName != null
            ? Value(senderName.trim())
            : const Value.absent(),
        senderIdentifier: senderIdentifier != null
            ? Value(senderIdentifier.trim())
            : const Value.absent(),
        bankId: clearBankId
            ? const Value(null)
            : (bankId != null ? Value(bankId) : const Value.absent()),
        accountId: clearAccountId
            ? const Value(null)
            : (accountId != null ? Value(accountId) : const Value.absent()),
        isEnabled: isEnabled != null ? Value(isEnabled) : const Value.absent(),
        updatedAt: Value(DateTime.now()),
      ),
    );
    await syncConfigToNative();
  }

  Future<void> deleteSender(int id) async {
    await (_db.update(
      _db.pendingBankSuggestions,
    )..where((s) => s.senderRuleId.equals(id))).write(
      const PendingBankSuggestionsCompanion(senderRuleId: Value(null)),
    );
    await (_db.delete(
      _db.monitoredBankSenders,
    )..where((s) => s.id.equals(id))).go();
    await syncConfigToNative();
  }

  // ---------------------------------------------------------------------------
  // Monitoring Toggle & Native Sync
  // ---------------------------------------------------------------------------

  Future<bool> isSmsMonitoringEnabled() async {
    final row = await (_db.select(
      _db.appSettings,
    )..where((s) => s.key.equals(keySmsEnabled))).getSingleOrNull();
    return row?.value == 'true';
  }

  Future<bool> isNotificationMonitoringEnabled() async {
    final row = await (_db.select(
      _db.appSettings,
    )..where((s) => s.key.equals(keyNotificationEnabled))).getSingleOrNull();
    return row?.value == 'true';
  }

  Future<void> setSmsMonitoringEnabled(bool enabled) async {
    await _setSetting(keySmsEnabled, enabled ? 'true' : 'false');
    await syncConfigToNative();
  }

  Future<void> setNotificationMonitoringEnabled(bool enabled) async {
    await _setSetting(keyNotificationEnabled, enabled ? 'true' : 'false');
    await syncConfigToNative();
  }

  Future<void> syncConfigToNative() async {
    final smsEnabled = await isSmsMonitoringEnabled();
    final notificationEnabled = await isNotificationMonitoringEnabled();
    final senders = await getSenders();

    final allowedSms = senders
        .where((s) => s.isEnabled && s.sourceType == 'sms')
        .map((s) => s.senderIdentifier.trim())
        .where((v) => v.isNotEmpty)
        .toList();

    final allowedPackages = senders
        .where((s) => s.isEnabled && s.sourceType == 'notification')
        .map((s) => s.senderIdentifier.trim())
        .where((v) => v.isNotEmpty)
        .toList();

    await _nativeBridge.syncMonitoringConfig(
      smsEnabled: smsEnabled,
      notificationEnabled: notificationEnabled,
      allowedSmsSenders: allowedSms,
      allowedNotificationPackages: allowedPackages,
    );
  }

  // ---------------------------------------------------------------------------
  // Event Ingestion & Review Queue
  // ---------------------------------------------------------------------------

  /// Parses an incoming raw bank event and stores it strictly as a `pending`
  /// suggestion for user review. Never auto-posts to transactions or balances.
  Future<int?> ingestRawEvent({
    required String sourceType,
    required String senderIdentifier,
    required String text,
    required DateTime receivedAt,
  }) async {
    final normalizedSource = sourceType == 'sms' ? 'sms' : 'notification';
    final parsed = BankMessageParser.parse(
      sender: senderIdentifier,
      rawText: text,
      receivedAt: receivedAt,
    );
    if (parsed == null) return null;

    // Pre-check deduplication hash.
    final duplicate =
        await (_db.select(_db.pendingBankSuggestions)
              ..where((s) => s.contentHash.equals(parsed.contentHash)))
            .getSingleOrNull();
    if (duplicate != null) return null;

    final existingTx = await (_db.select(
      _db.transactions,
    )..where((t) => t.dedupeKey.equals(parsed.contentHash))).getSingleOrNull();
    if (existingTx != null) return null;

    final matchedRule = await _matchSenderRule(
      sourceType: normalizedSource,
      senderIdentifier: senderIdentifier,
    );

    try {
      return await _db
          .into(_db.pendingBankSuggestions)
          .insert(
            PendingBankSuggestionsCompanion.insert(
              sourceType: normalizedSource,
              senderIdentifier: senderIdentifier.trim(),
              senderRuleId: Value(matchedRule?.id),
              bankId: Value(matchedRule?.bankId),
              accountId: Value(matchedRule?.accountId),
              suggestedDirection: Value(parsed.suggestedDirection),
              amountMinor: Value(parsed.amountMinor),
              currency: Value(parsed.currency?.code),
              snippet: parsed.snippet,
              contentHash: parsed.contentHash,
              receivedAt: receivedAt,
              status: const Value('pending'),
              createdAt: Value(DateTime.now()),
            ),
          );
    } catch (_) {
      // Unique constraint race fallback: treat duplicate silently.
      return null;
    }
  }

  Future<int> drainNativeEvents() async {
    final events = await _nativeBridge.drainPendingBankEvents();
    var inserted = 0;
    for (final event in events) {
      final id = await ingestRawEvent(
        sourceType: event.sourceType,
        senderIdentifier: event.senderIdentifier,
        text: event.text,
        receivedAt: event.receivedAt,
      );
      if (id != null) inserted++;
    }
    return inserted;
  }

  Stream<List<PendingBankSuggestion>> watchPendingSuggestions() {
    return (_db.select(_db.pendingBankSuggestions)
          ..where((s) => s.status.equals('pending'))
          ..orderBy([(s) => OrderingTerm.desc(s.receivedAt)]))
        .watch();
  }

  Future<List<PendingBankSuggestion>> getPendingSuggestions() {
    return (_db.select(_db.pendingBankSuggestions)
          ..where((s) => s.status.equals('pending'))
          ..orderBy([(s) => OrderingTerm.desc(s.receivedAt)]))
        .get();
  }

  /// Approves a pending suggestion atomically: validates inputs, creates the
  /// confirmed transaction with `dedupeKey: suggestion.contentHash`, and marks
  /// the suggestion as `approved`.
  Future<int> approveSuggestion({
    required int suggestionId,
    required int accountId,
    required String direction,
    required int amountMinor,
    required CurrencyCode currency,
    int? categoryId,
    String? description,
    DateTime? date,
    String? notes,
  }) async {
    if (direction != 'income' && direction != 'expense') {
      throw ValidationException('Invalid transaction direction: $direction');
    }
    if (amountMinor <= 0) {
      throw const ValidationException('Amount must be greater than zero.');
    }

    return _db.transaction(() async {
      final suggestion = await (_db.select(
        _db.pendingBankSuggestions,
      )..where((s) => s.id.equals(suggestionId))).getSingleOrNull();
      if (suggestion == null) {
        throw ValidationException(
          'Pending suggestion not found (id=$suggestionId).',
        );
      }
      if (suggestion.status != 'pending') {
        throw const DuplicateOperationException(
          'This suggestion has already been reviewed.',
        );
      }

      final account = await (_db.select(
        _db.accounts,
      )..where((a) => a.id.equals(accountId))).getSingleOrNull();
      if (account == null) {
        throw ValidationException('Account not found (id=$accountId).');
      }
      if (account.currency != currency.code) {
        throw CurrencyMismatchException(
          'Suggestion currency (${currency.code}) does not match account currency (${account.currency}).',
        );
      }

      if (categoryId != null) {
        final cat = await (_db.select(
          _db.categories,
        )..where((c) => c.id.equals(categoryId))).getSingleOrNull();
        if (cat == null) {
          throw ValidationException('Category not found (id=$categoryId).');
        }
      }

      final dupTx =
          await (_db.select(_db.transactions)
                ..where((t) => t.dedupeKey.equals(suggestion.contentHash)))
              .getSingleOrNull();
      if (dupTx != null) {
        throw const DuplicateOperationException(
          'A transaction for this bank event has already been posted.',
        );
      }

      final now = DateTime.now();
      final source = suggestion.sourceType == 'sms'
          ? 'sms_suggestion'
          : 'notification_suggestion';

      final txId = await _db
          .into(_db.transactions)
          .insert(
            TransactionsCompanion.insert(
              type: direction,
              accountId: accountId,
              categoryId: Value(categoryId),
              amountMinor: amountMinor,
              currency: currency.code,
              description: Value(
                (description != null && description.trim().isNotEmpty)
                    ? description.trim()
                    : suggestion.snippet,
              ),
              date: date ?? suggestion.receivedAt,
              notes: Value(
                notes != null && notes.trim().isNotEmpty ? notes.trim() : null,
              ),
              source: Value(source),
              dedupeKey: Value(suggestion.contentHash),
              createdAt: Value(now),
              updatedAt: Value(now),
            ),
          );

      await (_db.update(
        _db.pendingBankSuggestions,
      )..where((s) => s.id.equals(suggestionId))).write(
        PendingBankSuggestionsCompanion(
          status: const Value('approved'),
          accountId: Value(accountId),
          bankId: Value(account.bankId),
          resolvedTransactionId: Value(txId),
        ),
      );

      return txId;
    });
  }

  /// Rejects a pending suggestion without altering any transaction or balance.
  Future<void> rejectSuggestion(int id) async {
    final existing = await (_db.select(
      _db.pendingBankSuggestions,
    )..where((s) => s.id.equals(id))).getSingleOrNull();
    if (existing == null) {
      throw ValidationException('Pending suggestion not found (id=$id).');
    }
    if (existing.status != 'pending') return;

    await (_db.update(
      _db.pendingBankSuggestions,
    )..where((s) => s.id.equals(id))).write(
      const PendingBankSuggestionsCompanion(status: Value('rejected')),
    );
  }

  // ---------------------------------------------------------------------------
  // Internal helpers
  // ---------------------------------------------------------------------------

  Future<MonitoredBankSender?> _matchSenderRule({
    required String sourceType,
    required String senderIdentifier,
  }) async {
    final normalized = senderIdentifier.trim().toLowerCase();
    if (normalized.isEmpty) return null;

    final senders = await (_db.select(
      _db.monitoredBankSenders,
    )..where((s) => s.sourceType.equals(sourceType))).get();

    for (final s in senders) {
      final candidate = s.senderIdentifier.trim().toLowerCase();
      if (candidate == normalized || normalized.contains(candidate)) {
        return s;
      }
    }
    return null;
  }

  Future<void> _setSetting(String key, String value) async {
    await _db
        .into(_db.appSettings)
        .insert(
          AppSettingsCompanion.insert(
            key: key,
            value: value,
            updatedAt: Value(DateTime.now()),
          ),
          mode: InsertMode.insertOrReplace,
        );
  }
}
