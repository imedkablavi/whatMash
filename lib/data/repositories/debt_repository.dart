import 'dart:async';

import 'package:drift/drift.dart';

import '../../core/currency.dart';
import '../../core/errors/app_exception.dart';
import '../database/app_database.dart';

class InstallmentInput {
  const InstallmentInput({
    required this.installmentNumber,
    required this.amountMinor,
    required this.dueDate,
  });

  final int installmentNumber;
  final int amountMinor;
  final DateTime dueDate;
}

class DebtSummary {
  const DebtSummary({
    required this.debt,
    required this.paidMinor,
    required this.remainingMinor,
    required this.installments,
    required this.payments,
    this.linkedBank,
    this.linkedAccount,
  });

  final Debt debt;
  final int paidMinor;
  final int remainingMinor;
  final List<DebtInstallment> installments;
  final List<DebtPayment> payments;
  final Bank? linkedBank;
  final Account? linkedAccount;

  CurrencyCode get currency => CurrencyCode.fromCode(debt.currency);
  double get progress =>
      debt.principalMinor > 0 ? paidMinor / debt.principalMinor : 0.0;
}

class UpcomingInstallment {
  const UpcomingInstallment({
    required this.installment,
    required this.debt,
    required this.remainingMinor,
    required this.isOverdue,
  });

  final DebtInstallment installment;
  final Debt debt;
  final int remainingMinor;
  final bool isOverdue;

  CurrencyCode get currency => CurrencyCode.fromCode(debt.currency);
}

class DebtRepository {
  DebtRepository(this._db);

  final AppDatabase _db;

  static const Set<String> _validDirections = {'owed_by_me', 'owed_to_me'};
  static const Set<String> _validPaymentKinds = {
    'cash_payment',
    'adjustment',
    'settlement',
  };

  // ---------------------------------------------------------------------------
  // CRUD
  // ---------------------------------------------------------------------------

  /// Creates a debt record and optional installment schedule.
  /// Never creates a transaction or alters any account balance.
  Future<int> createDebt({
    required String counterparty,
    required int principalMinor,
    required CurrencyCode currency,
    required String direction,
    required DateTime createdDate,
    DateTime? dueDate,
    String description = '',
    int? linkedAccountId,
    String? notes,
    int? installmentCount,
    DateTime? firstInstallmentDate,
    int? intervalDays,
    List<InstallmentInput>? customInstallments,
  }) async {
    final trimmedCounterparty = counterparty.trim();
    if (trimmedCounterparty.isEmpty) {
      throw const ValidationException('Counterparty name cannot be empty.');
    }
    if (principalMinor <= 0) {
      throw const ValidationException(
        'Debt principal must be greater than zero.',
      );
    }
    if (!_validDirections.contains(direction)) {
      throw ValidationException('Invalid debt direction: $direction');
    }

    final installmentsToInsert = _buildInstallmentPlan(
      principalMinor: principalMinor,
      createdDate: createdDate,
      dueDate: dueDate,
      installmentCount: installmentCount,
      firstInstallmentDate: firstInstallmentDate,
      intervalDays: intervalDays,
      customInstallments: customInstallments,
    );

    final effectiveDueDate =
        dueDate ??
        (installmentsToInsert.isNotEmpty
            ? installmentsToInsert.last.dueDate
            : null);

    return _db.transaction(() async {
      if (linkedAccountId != null) {
        final account = await (_db.select(
          _db.accounts,
        )..where((a) => a.id.equals(linkedAccountId))).getSingleOrNull();
        if (account == null) {
          throw ValidationException(
            'Linked account not found (id=$linkedAccountId).',
          );
        }
        if (account.currency != currency.code) {
          throw CurrencyMismatchException(
            'Linked account currency (${account.currency}) does not match debt currency (${currency.code}).',
          );
        }
      }

      final now = DateTime.now();
      final initialStatus = _isDateOverdue(effectiveDueDate, now)
          ? 'overdue'
          : 'active';

      final debtId = await _db
          .into(_db.debts)
          .insert(
            DebtsCompanion.insert(
              counterparty: trimmedCounterparty,
              principalMinor: principalMinor,
              currency: currency.code,
              direction: direction,
              createdDate: createdDate,
              dueDate: Value(effectiveDueDate),
              description: Value(description.trim()),
              linkedAccountId: Value(linkedAccountId),
              status: Value(initialStatus),
              notes: Value(_normalizeNullable(notes)),
              createdAt: Value(now),
              updatedAt: Value(now),
            ),
          );

      for (final inst in installmentsToInsert) {
        final instStatus = _isDateOverdue(inst.dueDate, now)
            ? 'overdue'
            : 'pending';
        await _db
            .into(_db.debtInstallments)
            .insert(
              DebtInstallmentsCompanion.insert(
                debtId: debtId,
                installmentNumber: inst.installmentNumber,
                amountMinor: inst.amountMinor,
                paidMinor: const Value(0),
                dueDate: inst.dueDate,
                status: Value(instStatus),
                createdAt: Value(now),
                updatedAt: Value(now),
              ),
            );
      }

      return debtId;
    });
  }

  Future<void> updateDebt({
    required int id,
    String? counterparty,
    DateTime? dueDate,
    bool clearDueDate = false,
    String? description,
    int? linkedAccountId,
    bool clearLinkedAccount = false,
    String? notes,
    bool clearNotes = false,
  }) async {
    await _db.transaction(() async {
      final existing = await (_db.select(
        _db.debts,
      )..where((d) => d.id.equals(id))).getSingleOrNull();
      if (existing == null) {
        throw ValidationException('Debt not found (id=$id).');
      }

      if (counterparty != null && counterparty.trim().isEmpty) {
        throw const ValidationException('Counterparty name cannot be empty.');
      }

      if (linkedAccountId != null) {
        final account = await (_db.select(
          _db.accounts,
        )..where((a) => a.id.equals(linkedAccountId))).getSingleOrNull();
        if (account == null) {
          throw ValidationException(
            'Linked account not found (id=$linkedAccountId).',
          );
        }
        if (account.currency != existing.currency) {
          throw CurrencyMismatchException(
            'Linked account currency (${account.currency}) does not match debt currency (${existing.currency}).',
          );
        }
      }

      await (_db.update(_db.debts)..where((d) => d.id.equals(id))).write(
        DebtsCompanion(
          counterparty: counterparty != null
              ? Value(counterparty.trim())
              : const Value.absent(),
          dueDate: clearDueDate
              ? const Value(null)
              : (dueDate != null ? Value(dueDate) : const Value.absent()),
          description: description != null
              ? Value(description.trim())
              : const Value.absent(),
          linkedAccountId: clearLinkedAccount
              ? const Value(null)
              : (linkedAccountId != null
                    ? Value(linkedAccountId)
                    : const Value.absent()),
          notes: clearNotes
              ? const Value(null)
              : (notes != null
                    ? Value(_normalizeNullable(notes))
                    : const Value.absent()),
          updatedAt: Value(DateTime.now()),
        ),
      );

      await _recalculateDebtStatus(id, DateTime.now());
    });
  }

  Future<void> deleteDebt(int id, {bool forceWithPayments = false}) async {
    await _db.transaction(() async {
      final existing = await (_db.select(
        _db.debts,
      )..where((d) => d.id.equals(id))).getSingleOrNull();
      if (existing == null) {
        throw ValidationException('Debt not found (id=$id).');
      }

      final payments = await (_db.select(
        _db.debtPayments,
      )..where((p) => p.debtId.equals(id))).get();

      if (payments.isNotEmpty && !forceWithPayments) {
        throw const ProtectedEntityException(
          'Cannot delete a debt that already has recorded payments.',
          code: 'debt_has_payments',
        );
      }

      // Delete payments first (and unlink any associated cash transactions)
      // while leaving cash transactions untouched unless explicitly removed.
      await (_db.delete(
        _db.debtPayments,
      )..where((p) => p.debtId.equals(id))).go();
      await (_db.delete(
        _db.debtInstallments,
      )..where((i) => i.debtId.equals(id))).go();
      await (_db.delete(_db.debts)..where((d) => d.id.equals(id))).go();
    });
  }

  // ---------------------------------------------------------------------------
  // Payments
  // ---------------------------------------------------------------------------

  Future<int> recordPayment({
    required int debtId,
    required int amountMinor,
    required DateTime paymentDate,
    String paymentKind = 'cash_payment',
    int? installmentId,
    int? accountId,
    String? idempotencyKey,
    String? notes,
  }) async {
    return _db.transaction(() async {
      return _recordPaymentInTx(
        debtId: debtId,
        amountMinor: amountMinor,
        paymentDate: paymentDate,
        paymentKind: paymentKind,
        installmentId: installmentId,
        accountId: accountId,
        idempotencyKey: idempotencyKey,
        notes: notes,
      );
    });
  }

  Future<List<int>> payMultipleInstallments({
    required int debtId,
    required List<int> installmentIds,
    required int accountId,
    required DateTime paymentDate,
    String? notes,
    String? idempotencyPrefix,
  }) async {
    if (installmentIds.isEmpty) {
      throw const ValidationException(
        'Select at least one installment to pay.',
      );
    }

    final uniqueIds = installmentIds.toSet().toList();
    return _db.transaction(() async {
      final debt = await (_db.select(
        _db.debts,
      )..where((d) => d.id.equals(debtId))).getSingleOrNull();
      if (debt == null) {
        throw ValidationException('Debt not found (id=$debtId).');
      }

      final account = await (_db.select(
        _db.accounts,
      )..where((a) => a.id.equals(accountId))).getSingleOrNull();
      if (account == null) {
        throw ValidationException('Account not found (id=$accountId).');
      }
      if (account.currency != debt.currency) {
        throw CurrencyMismatchException(
          'Account currency (${account.currency}) does not match debt currency (${debt.currency}).',
        );
      }

      final allInstallments =
          await (_db.select(_db.debtInstallments)
                ..where((i) => i.debtId.equals(debtId) & i.id.isIn(uniqueIds))
                ..orderBy([(i) => OrderingTerm.asc(i.installmentNumber)]))
              .get();

      if (allInstallments.length != uniqueIds.length) {
        throw const ValidationException(
          'One or more selected installments do not belong to this debt.',
        );
      }

      final paymentIds = <int>[];
      for (final inst in allInstallments) {
        final instRemaining = inst.amountMinor - inst.paidMinor;
        if (instRemaining <= 0) {
          throw ValidationException(
            'Installment #${inst.installmentNumber} is already paid.',
          );
        }

        final idemKey = idempotencyPrefix != null
            ? '${idempotencyPrefix}_inst_${inst.id}'
            : null;

        final paymentId = await _recordPaymentInTx(
          debtId: debtId,
          amountMinor: instRemaining,
          paymentDate: paymentDate,
          paymentKind: 'cash_payment',
          installmentId: inst.id,
          accountId: accountId,
          idempotencyKey: idemKey,
          notes: notes,
        );
        paymentIds.add(paymentId);
      }

      return paymentIds;
    });
  }

  Future<int> _recordPaymentInTx({
    required int debtId,
    required int amountMinor,
    required DateTime paymentDate,
    required String paymentKind,
    int? installmentId,
    int? accountId,
    String? idempotencyKey,
    String? notes,
  }) async {
    if (amountMinor <= 0) {
      throw const ValidationException(
        'Payment amount must be greater than zero.',
      );
    }
    if (!_validPaymentKinds.contains(paymentKind)) {
      throw ValidationException('Invalid payment kind: $paymentKind');
    }

    final normalizedKey = _normalizeNullable(idempotencyKey);
    if (normalizedKey != null) {
      final existingKey =
          await (_db.select(_db.debtPayments)
                ..where((p) => p.idempotencyKey.equals(normalizedKey)))
              .getSingleOrNull();
      if (existingKey != null) {
        throw const DuplicateOperationException(
          'Duplicate payment rejected (idempotency key already used).',
        );
      }
    }

    final debt = await (_db.select(
      _db.debts,
    )..where((d) => d.id.equals(debtId))).getSingleOrNull();
    if (debt == null) {
      throw ValidationException('Debt not found (id=$debtId).');
    }

    final existingPayments = await (_db.select(
      _db.debtPayments,
    )..where((p) => p.debtId.equals(debtId))).get();
    final paidSoFar = existingPayments.fold<int>(
      0,
      (sum, p) => sum + p.amountMinor,
    );
    final remainingMinor = debt.principalMinor - paidSoFar;
    if (amountMinor > remainingMinor) {
      throw ValidationException(
        'Payment amount exceeds remaining debt balance.',
      );
    }

    final now = DateTime.now();
    int? cashTransactionId;
    int? validatedAccountId;

    if (paymentKind == 'cash_payment') {
      if (accountId == null) {
        throw const ValidationException(
          'A cash payment requires a valid account.',
        );
      }
      final account = await (_db.select(
        _db.accounts,
      )..where((a) => a.id.equals(accountId))).getSingleOrNull();
      if (account == null) {
        throw ValidationException('Account not found (id=$accountId).');
      }
      if (account.currency != debt.currency) {
        throw CurrencyMismatchException(
          'Account currency (${account.currency}) does not match debt currency (${debt.currency}).',
        );
      }
      validatedAccountId = accountId;

      final txType = debt.direction == 'owed_by_me'
          ? 'debt_repayment'
          : 'debt_collection';
      final description = debt.direction == 'owed_by_me'
          ? 'Debt repayment: ${debt.counterparty}'
          : 'Debt collection: ${debt.counterparty}';

      cashTransactionId = await _db
          .into(_db.transactions)
          .insert(
            TransactionsCompanion.insert(
              type: txType,
              accountId: accountId,
              amountMinor: amountMinor,
              currency: debt.currency,
              description: Value(description),
              date: paymentDate,
              notes: Value(_normalizeNullable(notes)),
              source: const Value('debt_payment'),
              dedupeKey: Value(
                normalizedKey != null ? 'debt_pay_$normalizedKey' : null,
              ),
              createdAt: Value(now),
              updatedAt: Value(now),
            ),
          );
    } else if (accountId != null) {
      final account = await (_db.select(
        _db.accounts,
      )..where((a) => a.id.equals(accountId))).getSingleOrNull();
      if (account == null) {
        throw ValidationException('Account not found (id=$accountId).');
      }
      if (account.currency != debt.currency) {
        throw CurrencyMismatchException(
          'Account currency (${account.currency}) does not match debt currency (${debt.currency}).',
        );
      }
      validatedAccountId = accountId;
    }

    if (installmentId != null) {
      final target =
          await (_db.select(_db.debtInstallments)..where(
                (i) => i.id.equals(installmentId) & i.debtId.equals(debtId),
              ))
              .getSingleOrNull();
      if (target == null) {
        throw ValidationException(
          'Installment not found for this debt (id=$installmentId).',
        );
      }
    }

    final paymentId = await _db
        .into(_db.debtPayments)
        .insert(
          DebtPaymentsCompanion.insert(
            debtId: debtId,
            installmentId: Value(installmentId),
            accountId: Value(validatedAccountId),
            amountMinor: amountMinor,
            currency: debt.currency,
            paymentDate: paymentDate,
            paymentKind: Value(paymentKind),
            cashTransactionId: Value(cashTransactionId),
            idempotencyKey: Value(normalizedKey),
            notes: Value(_normalizeNullable(notes)),
            createdAt: Value(now),
          ),
        );

    await _allocatePaymentToInstallments(
      debtId: debtId,
      amountMinor: amountMinor,
      paymentDate: paymentDate,
      targetInstallmentId: installmentId,
      now: now,
    );

    await _recalculateDebtStatus(debtId, now);

    return paymentId;
  }

  Future<void> _allocatePaymentToInstallments({
    required int debtId,
    required int amountMinor,
    required DateTime paymentDate,
    int? targetInstallmentId,
    required DateTime now,
  }) async {
    final installments =
        await (_db.select(_db.debtInstallments)
              ..where((i) => i.debtId.equals(debtId))
              ..orderBy([(i) => OrderingTerm.asc(i.installmentNumber)]))
            .get();
    if (installments.isEmpty) return;

    var remainingToAllocate = amountMinor;

    // Prioritize targeted installment if specified.
    final ordered = <DebtInstallment>[];
    if (targetInstallmentId != null) {
      for (final inst in installments) {
        if (inst.id == targetInstallmentId) {
          ordered.add(inst);
          break;
        }
      }
    }
    for (final inst in installments) {
      if (inst.id != targetInstallmentId) {
        ordered.add(inst);
      }
    }

    for (final inst in ordered) {
      if (remainingToAllocate <= 0) break;
      final owed = inst.amountMinor - inst.paidMinor;
      if (owed <= 0) continue;

      final applied = remainingToAllocate < owed ? remainingToAllocate : owed;
      final newPaid = inst.paidMinor + applied;
      remainingToAllocate -= applied;

      String newStatus;
      DateTime? paidAt;
      if (newPaid >= inst.amountMinor) {
        newStatus = 'paid';
        paidAt = paymentDate;
      } else if (newPaid > 0) {
        newStatus = _isDateOverdue(inst.dueDate, now)
            ? 'overdue'
            : 'partially_paid';
        paidAt = null;
      } else {
        newStatus = _isDateOverdue(inst.dueDate, now) ? 'overdue' : 'pending';
        paidAt = null;
      }

      await (_db.update(
        _db.debtInstallments,
      )..where((i) => i.id.equals(inst.id))).write(
        DebtInstallmentsCompanion(
          paidMinor: Value(newPaid),
          status: Value(newStatus),
          paidAt: Value(paidAt),
          updatedAt: Value(now),
        ),
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Statuses & Queries
  // ---------------------------------------------------------------------------

  Future<void> refreshOverdueStatuses([DateTime? now]) async {
    final reference = now ?? DateTime.now();
    await _db.transaction(() async {
      final debts = await _db.select(_db.debts).get();
      for (final debt in debts) {
        await _recalculateDebtStatus(debt.id, reference);
      }
    });
  }

  Future<DebtSummary?> getDebtSummary(int debtId) async {
    final debt = await (_db.select(
      _db.debts,
    )..where((d) => d.id.equals(debtId))).getSingleOrNull();
    if (debt == null) return null;

    final installments =
        await (_db.select(_db.debtInstallments)
              ..where((i) => i.debtId.equals(debtId))
              ..orderBy([(i) => OrderingTerm.asc(i.installmentNumber)]))
            .get();

    final payments =
        await (_db.select(_db.debtPayments)
              ..where((p) => p.debtId.equals(debtId))
              ..orderBy([
                (p) => OrderingTerm.desc(p.paymentDate),
                (p) => OrderingTerm.desc(p.id),
              ]))
            .get();

    Account? linkedAccount;
    Bank? linkedBank;
    if (debt.linkedAccountId != null) {
      linkedAccount = await (_db.select(
        _db.accounts,
      )..where((a) => a.id.equals(debt.linkedAccountId!))).getSingleOrNull();
      if (linkedAccount != null) {
        linkedBank = await (_db.select(
          _db.banks,
        )..where((b) => b.id.equals(linkedAccount!.bankId))).getSingleOrNull();
      }
    }

    final paidMinor = payments.fold<int>(0, (sum, p) => sum + p.amountMinor);
    final remainingMinor = (debt.principalMinor - paidMinor).clamp(
      0,
      debt.principalMinor,
    );

    return DebtSummary(
      debt: debt,
      paidMinor: paidMinor,
      remainingMinor: remainingMinor,
      installments: installments,
      payments: payments,
      linkedBank: linkedBank,
      linkedAccount: linkedAccount,
    );
  }

  Stream<List<DebtSummary>> watchDebtSummaries({
    String? direction,
    String? status,
  }) {
    late final StreamController<List<DebtSummary>> controller;
    List<Debt>? debts;
    List<DebtInstallment>? installments;
    List<DebtPayment>? payments;
    List<Account>? accounts;
    List<Bank>? banks;

    final subs = <StreamSubscription<Object?>>[];

    void emitIfReady() {
      if (controller.isClosed) return;
      if (debts == null ||
          installments == null ||
          payments == null ||
          accounts == null ||
          banks == null) {
        return;
      }

      final accountMap = {for (final a in accounts!) a.id: a};
      final bankMap = {for (final b in banks!) b.id: b};

      final instByDebt = <int, List<DebtInstallment>>{};
      for (final inst in installments!) {
        instByDebt.putIfAbsent(inst.debtId, () => []).add(inst);
      }
      for (final list in instByDebt.values) {
        list.sort((a, b) => a.installmentNumber.compareTo(b.installmentNumber));
      }

      final payByDebt = <int, List<DebtPayment>>{};
      for (final pay in payments!) {
        payByDebt.putIfAbsent(pay.debtId, () => []).add(pay);
      }
      for (final list in payByDebt.values) {
        list.sort((a, b) {
          final dateCmp = b.paymentDate.compareTo(a.paymentDate);
          if (dateCmp != 0) return dateCmp;
          return b.id.compareTo(a.id);
        });
      }

      final summaries = <DebtSummary>[];
      for (final debt in debts!) {
        if (direction != null && debt.direction != direction) continue;
        if (status != null && debt.status != status) continue;

        final debtPayments = payByDebt[debt.id] ?? const [];
        final paid = debtPayments.fold<int>(0, (s, p) => s + p.amountMinor);
        final remaining = (debt.principalMinor - paid).clamp(
          0,
          debt.principalMinor,
        );
        final linkedAccount = debt.linkedAccountId != null
            ? accountMap[debt.linkedAccountId!]
            : null;
        final linkedBank = linkedAccount != null
            ? bankMap[linkedAccount.bankId]
            : null;

        summaries.add(
          DebtSummary(
            debt: debt,
            paidMinor: paid,
            remainingMinor: remaining,
            installments: instByDebt[debt.id] ?? const [],
            payments: debtPayments,
            linkedBank: linkedBank,
            linkedAccount: linkedAccount,
          ),
        );
      }

      summaries.sort((a, b) {
        final aPaid = a.debt.status == 'paid' ? 1 : 0;
        final bPaid = b.debt.status == 'paid' ? 1 : 0;
        if (aPaid != bPaid) return aPaid - bPaid;

        final aDue = a.debt.dueDate;
        final bDue = b.debt.dueDate;
        if (aDue != null && bDue != null) return aDue.compareTo(bDue);
        if (aDue != null) return -1;
        if (bDue != null) return 1;
        return b.debt.createdDate.compareTo(a.debt.createdDate);
      });

      controller.add(summaries);
    }

    controller = StreamController<List<DebtSummary>>(
      onListen: () {
        subs.add(
          _db.select(_db.debts).watch().listen((d) {
            debts = d;
            emitIfReady();
          }, onError: controller.addError),
        );
        subs.add(
          _db.select(_db.debtInstallments).watch().listen((d) {
            installments = d;
            emitIfReady();
          }, onError: controller.addError),
        );
        subs.add(
          _db.select(_db.debtPayments).watch().listen((d) {
            payments = d;
            emitIfReady();
          }, onError: controller.addError),
        );
        subs.add(
          _db.select(_db.accounts).watch().listen((d) {
            accounts = d;
            emitIfReady();
          }, onError: controller.addError),
        );
        subs.add(
          _db.select(_db.banks).watch().listen((d) {
            banks = d;
            emitIfReady();
          }, onError: controller.addError),
        );
      },
      onCancel: () async {
        for (final sub in subs) {
          await sub.cancel();
        }
        subs.clear();
      },
    );

    return controller.stream;
  }

  Future<List<UpcomingInstallment>> getUpcomingInstallments({
    int daysAhead = 30,
    DateTime? now,
  }) async {
    final reference = now ?? DateTime.now();
    final cutoff = DateTime(
      reference.year,
      reference.month,
      reference.day,
      23,
      59,
      59,
    ).add(Duration(days: daysAhead));

    final debts = await _db.select(_db.debts).get();
    final debtMap = {for (final d in debts) d.id: d};

    final installments =
        await (_db.select(_db.debtInstallments)
              ..where(
                (i) =>
                    i.status.isNotValue('paid') &
                    i.dueDate.isSmallerOrEqualValue(cutoff),
              )
              ..orderBy([(i) => OrderingTerm.asc(i.dueDate)]))
            .get();

    final result = <UpcomingInstallment>[];
    for (final inst in installments) {
      final debt = debtMap[inst.debtId];
      if (debt == null || debt.status == 'paid') continue;
      final remaining = inst.amountMinor - inst.paidMinor;
      if (remaining <= 0) continue;

      result.add(
        UpcomingInstallment(
          installment: inst,
          debt: debt,
          remainingMinor: remaining,
          isOverdue: _isDateOverdue(inst.dueDate, reference),
        ),
      );
    }

    return result;
  }

  Future<({CurrencyTotals owedByMe, CurrencyTotals owedToMe})>
  computeOutstandingByDirectionAndCurrency() async {
    final debts = await _db.select(_db.debts).get();
    final payments = await _db.select(_db.debtPayments).get();

    final paidByDebt = <int, int>{};
    for (final pay in payments) {
      paidByDebt.update(
        pay.debtId,
        (value) => value + pay.amountMinor,
        ifAbsent: () => pay.amountMinor,
      );
    }

    var owedByMe = const CurrencyTotals();
    var owedToMe = const CurrencyTotals();

    for (final debt in debts) {
      final paid = paidByDebt[debt.id] ?? 0;
      final remaining = debt.principalMinor - paid;
      if (remaining <= 0) continue;

      final curr = CurrencyCode.fromCode(debt.currency);
      if (debt.direction == 'owed_by_me') {
        owedByMe = owedByMe.add(curr, remaining);
      } else if (debt.direction == 'owed_to_me') {
        owedToMe = owedToMe.add(curr, remaining);
      }
    }

    return (owedByMe: owedByMe, owedToMe: owedToMe);
  }

  // ---------------------------------------------------------------------------
  // Internal helpers
  // ---------------------------------------------------------------------------

  List<InstallmentInput> _buildInstallmentPlan({
    required int principalMinor,
    required DateTime createdDate,
    DateTime? dueDate,
    int? installmentCount,
    DateTime? firstInstallmentDate,
    int? intervalDays,
    List<InstallmentInput>? customInstallments,
  }) {
    if (customInstallments != null && customInstallments.isNotEmpty) {
      var sum = 0;
      for (final inst in customInstallments) {
        if (inst.amountMinor <= 0) {
          throw const ValidationException(
            'Each installment amount must be greater than zero.',
          );
        }
        sum += inst.amountMinor;
      }
      if (sum != principalMinor) {
        throw const ValidationException(
          'Installment plan amounts must equal the debt principal exactly.',
        );
      }
      final sorted = [...customInstallments]
        ..sort((a, b) => a.installmentNumber.compareTo(b.installmentNumber));
      return sorted;
    }

    if (installmentCount == null || installmentCount <= 0) {
      return const [];
    }
    if (installmentCount > principalMinor) {
      throw const ValidationException(
        'Installment count cannot exceed principal in minor units.',
      );
    }
    if (intervalDays != null && intervalDays <= 0) {
      throw const ValidationException('Interval days must be positive.');
    }

    final baseAmount = principalMinor ~/ installmentCount;
    final remainder = principalMinor % installmentCount;
    final start =
        firstInstallmentDate ?? dueDate ?? _addMonthsClamped(createdDate, 1);

    final plan = <InstallmentInput>[];
    for (var i = 0; i < installmentCount; i++) {
      final isLast = i == installmentCount - 1;
      final amount = isLast ? baseAmount + remainder : baseAmount;
      final instDue = intervalDays != null
          ? start.add(Duration(days: intervalDays * i))
          : _addMonthsClamped(start, i);

      plan.add(
        InstallmentInput(
          installmentNumber: i + 1,
          amountMinor: amount,
          dueDate: instDue,
        ),
      );
    }
    return plan;
  }

  Future<void> _recalculateDebtStatus(int debtId, DateTime now) async {
    final debt = await (_db.select(
      _db.debts,
    )..where((d) => d.id.equals(debtId))).getSingleOrNull();
    if (debt == null) return;

    final payments = await (_db.select(
      _db.debtPayments,
    )..where((p) => p.debtId.equals(debtId))).get();
    final paid = payments.fold<int>(0, (sum, p) => sum + p.amountMinor);

    final installments = await (_db.select(
      _db.debtInstallments,
    )..where((i) => i.debtId.equals(debtId))).get();

    var hasOverdueInstallment = false;
    for (final inst in installments) {
      String newInstStatus;
      if (inst.paidMinor >= inst.amountMinor) {
        newInstStatus = 'paid';
      } else if (_isDateOverdue(inst.dueDate, now)) {
        newInstStatus = 'overdue';
        hasOverdueInstallment = true;
      } else if (inst.paidMinor > 0) {
        newInstStatus = 'partially_paid';
      } else {
        newInstStatus = 'pending';
      }

      if (newInstStatus != inst.status) {
        await (_db.update(
          _db.debtInstallments,
        )..where((i) => i.id.equals(inst.id))).write(
          DebtInstallmentsCompanion(
            status: Value(newInstStatus),
            updatedAt: Value(now),
          ),
        );
      }
    }

    String newDebtStatus;
    if (paid >= debt.principalMinor) {
      newDebtStatus = 'paid';
    } else if (hasOverdueInstallment || _isDateOverdue(debt.dueDate, now)) {
      newDebtStatus = 'overdue';
    } else if (paid > 0) {
      newDebtStatus = 'partially_paid';
    } else {
      newDebtStatus = 'active';
    }

    if (newDebtStatus != debt.status) {
      await (_db.update(_db.debts)..where((d) => d.id.equals(debtId))).write(
        DebtsCompanion(status: Value(newDebtStatus), updatedAt: Value(now)),
      );
    }
  }

  DateTime _addMonthsClamped(DateTime base, int monthsToAdd) {
    final totalMonths = (base.month - 1) + monthsToAdd;
    final targetYear = base.year + (totalMonths ~/ 12);
    final targetMonth = (totalMonths % 12) + 1;
    final lastDay = DateTime(targetYear, targetMonth + 1, 0).day;
    final targetDay = base.day > lastDay ? lastDay : base.day;
    return DateTime(
      targetYear,
      targetMonth,
      targetDay,
      base.hour,
      base.minute,
      base.second,
    );
  }

  bool _isDateOverdue(DateTime? dueDate, DateTime now) {
    if (dueDate == null) return false;
    final dueDay = DateTime(dueDate.year, dueDate.month, dueDate.day);
    final today = DateTime(now.year, now.month, now.day);
    return dueDay.isBefore(today);
  }

  String? _normalizeNullable(String? value) {
    if (value == null) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
