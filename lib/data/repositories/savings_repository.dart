import 'dart:async';
import 'dart:math' as math;

import 'package:drift/drift.dart';

import '../../core/currency.dart';
import '../../core/errors/app_exception.dart';
import '../database/app_database.dart';
import 'transaction_repository.dart';

class SavingsGoalSummary {
  const SavingsGoalSummary({
    required this.goal,
    required this.savedMinor,
    required this.remainingMinor,
    required this.progressRatio,
    this.linkedAccountName,
    this.linkedBankName,
    required this.contributionCount,
  });

  final SavingsGoal goal;
  final int savedMinor;
  final int remainingMinor;
  final double progressRatio;
  final String? linkedAccountName;
  final String? linkedBankName;
  final int contributionCount;

  CurrencyCode get currency => CurrencyCode.fromCode(goal.currency);
  bool get isTargetReached => savedMinor >= goal.targetAmountMinor;
  bool get isCompleted => goal.status == 'completed';
  bool get isLinkedAccount => goal.allocationMode == 'linked_account';
}

/// Repository for savings goals and their contributions.
///
/// Accounting invariants:
/// - Contributions NEVER create `expense` or `income` transactions.
/// - `virtual` goals record `virtual_allocation` entries only; bank account
///   balances are completely untouched.
/// - `linked_account` goals execute real internal transfers via
///   [TransactionRepository.addTransfer] inside the same database transaction
///   and link `transferId` on the contribution row.
/// - Currency totals are strictly separated into TRY and USD.
class SavingsRepository {
  SavingsRepository(this._db) : _txRepo = TransactionRepository(_db);

  final AppDatabase _db;
  final TransactionRepository _txRepo;

  static const Set<String> _validAllocationModes = {
    'virtual',
    'linked_account',
  };

  static const Set<String> _validStatuses = {
    'active',
    'completed',
    'paused',
    'cancelled',
  };

  static const Set<String> _validContributionKinds = {'deposit', 'withdrawal'};

  // ---------------------------------------------------------------------------
  // Goal CRUD
  // ---------------------------------------------------------------------------

  Future<int> createGoal({
    required String name,
    required int targetAmountMinor,
    required CurrencyCode currency,
    DateTime? targetDate,
    String allocationMode = 'virtual',
    int? linkedAccountId,
    String status = 'active',
    String iconName = 'savings',
    String colorHex = '#059669',
    String? notes,
  }) async {
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      throw const ValidationException('Goal name cannot be empty.');
    }
    if (targetAmountMinor <= 0) {
      throw const ValidationException(
        'Target amount must be greater than zero.',
      );
    }
    if (!_validAllocationModes.contains(allocationMode)) {
      throw ValidationException('Invalid allocation mode: $allocationMode');
    }
    if (!_validStatuses.contains(status)) {
      throw ValidationException('Invalid savings goal status: $status');
    }

    return _db.transaction(() async {
      int? effectiveLinkedAccountId;
      if (allocationMode == 'linked_account') {
        if (linkedAccountId == null) {
          throw const ValidationException(
            'A linked account is required when allocation mode is linked_account.',
          );
        }
        await _validateLinkedAccount(linkedAccountId, currency);
        effectiveLinkedAccountId = linkedAccountId;
      }

      final now = DateTime.now();
      return _db
          .into(_db.savingsGoals)
          .insert(
            SavingsGoalsCompanion.insert(
              name: trimmedName,
              targetAmountMinor: targetAmountMinor,
              currency: currency.code,
              targetDate: Value(targetDate),
              allocationMode: Value(allocationMode),
              linkedAccountId: Value(effectiveLinkedAccountId),
              status: Value(status),
              iconName: Value(
                iconName.trim().isEmpty ? 'savings' : iconName.trim(),
              ),
              colorHex: Value(
                colorHex.trim().isEmpty ? '#059669' : colorHex.trim(),
              ),
              notes: Value(_normalizeNullable(notes)),
              createdAt: Value(now),
              updatedAt: Value(now),
            ),
          );
    });
  }

  Future<void> updateGoal({
    required int goalId,
    String? name,
    int? targetAmountMinor,
    DateTime? targetDate,
    bool clearTargetDate = false,
    String? allocationMode,
    int? linkedAccountId,
    bool clearLinkedAccount = false,
    String? status,
    String? iconName,
    String? colorHex,
    String? notes,
    bool clearNotes = false,
  }) async {
    await _db.transaction(() async {
      final existing = await (_db.select(
        _db.savingsGoals,
      )..where((g) => g.id.equals(goalId))).getSingleOrNull();
      if (existing == null) {
        throw ValidationException('Savings goal not found (id=$goalId).');
      }

      final effectiveName = name != null ? name.trim() : existing.name;
      if (effectiveName.isEmpty) {
        throw const ValidationException('Goal name cannot be empty.');
      }

      final effectiveTarget = targetAmountMinor ?? existing.targetAmountMinor;
      if (effectiveTarget <= 0) {
        throw const ValidationException(
          'Target amount must be greater than zero.',
        );
      }

      final effectiveMode = allocationMode ?? existing.allocationMode;
      if (!_validAllocationModes.contains(effectiveMode)) {
        throw ValidationException('Invalid allocation mode: $effectiveMode');
      }

      final effectiveStatusInput = status ?? existing.status;
      if (!_validStatuses.contains(effectiveStatusInput)) {
        throw ValidationException(
          'Invalid savings goal status: $effectiveStatusInput',
        );
      }

      final goalCurrency = CurrencyCode.fromCode(existing.currency);
      int? effectiveLinkedAccountId;
      if (effectiveMode == 'virtual') {
        effectiveLinkedAccountId = null;
      } else {
        effectiveLinkedAccountId = clearLinkedAccount
            ? null
            : (linkedAccountId ?? existing.linkedAccountId);
        if (effectiveLinkedAccountId == null) {
          throw const ValidationException(
            'A linked account is required when allocation mode is linked_account.',
          );
        }
        await _validateLinkedAccount(effectiveLinkedAccountId, goalCurrency);
      }

      var effectiveStatus = effectiveStatusInput;
      if (status == null && targetAmountMinor != null) {
        final savedMinor = await _computeSavedMinor(goalId);
        if (effectiveStatus == 'active' && savedMinor >= effectiveTarget) {
          effectiveStatus = 'completed';
        } else if (effectiveStatus == 'completed' &&
            savedMinor < effectiveTarget) {
          effectiveStatus = 'active';
        }
      }

      await (_db.update(
        _db.savingsGoals,
      )..where((g) => g.id.equals(goalId))).write(
        SavingsGoalsCompanion(
          name: Value(effectiveName),
          targetAmountMinor: Value(effectiveTarget),
          targetDate: clearTargetDate
              ? const Value(null)
              : (targetDate != null ? Value(targetDate) : const Value.absent()),
          allocationMode: Value(effectiveMode),
          linkedAccountId: Value(effectiveLinkedAccountId),
          status: Value(effectiveStatus),
          iconName: iconName != null && iconName.trim().isNotEmpty
              ? Value(iconName.trim())
              : const Value.absent(),
          colorHex: colorHex != null && colorHex.trim().isNotEmpty
              ? Value(colorHex.trim())
              : const Value.absent(),
          notes: clearNotes
              ? const Value(null)
              : (notes != null
                    ? Value(_normalizeNullable(notes))
                    : const Value.absent()),
          updatedAt: Value(DateTime.now()),
        ),
      );
    });
  }

  Future<void> updateStatus(int goalId, String status) async {
    if (!_validStatuses.contains(status)) {
      throw ValidationException('Invalid savings goal status: $status');
    }

    final updated =
        await (_db.update(
          _db.savingsGoals,
        )..where((g) => g.id.equals(goalId))).write(
          SavingsGoalsCompanion(
            status: Value(status),
            updatedAt: Value(DateTime.now()),
          ),
        );
    if (updated == 0) {
      throw ValidationException('Savings goal not found (id=$goalId).');
    }
  }

  /// Deletes a savings goal and its contribution rows (via cascade).
  ///
  /// Historical internal transfers are preserved by default so bank account
  /// balances remain accurate unless [deleteLinkedTransfers] is explicitly true.
  Future<void> deleteGoal(
    int goalId, {
    bool deleteLinkedTransfers = false,
  }) async {
    await _db.transaction(() async {
      final existing = await (_db.select(
        _db.savingsGoals,
      )..where((g) => g.id.equals(goalId))).getSingleOrNull();
      if (existing == null) {
        throw ValidationException('Savings goal not found (id=$goalId).');
      }

      List<int> transferIds = const [];
      if (deleteLinkedTransfers) {
        final contributions = await (_db.select(
          _db.savingsContributions,
        )..where((c) => c.goalId.equals(goalId))).get();
        transferIds = contributions
            .map((c) => c.transferId)
            .whereType<int>()
            .toSet()
            .toList();
      }

      await (_db.delete(
        _db.savingsGoals,
      )..where((g) => g.id.equals(goalId))).go();

      if (deleteLinkedTransfers) {
        for (final tid in transferIds) {
          final tr = await (_db.select(
            _db.transfers,
          )..where((t) => t.id.equals(tid))).getSingleOrNull();
          if (tr != null) {
            await _txRepo.deleteTransfer(tid);
          }
        }
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Queries & Streams
  // ---------------------------------------------------------------------------

  Stream<List<SavingsGoalSummary>> watchGoalSummaries({
    bool includeInactive = true,
  }) {
    late final StreamController<List<SavingsGoalSummary>> controller;
    List<SavingsGoal>? goals;
    List<SavingsContribution>? contributions;
    List<Account>? accounts;
    List<Bank>? banks;

    final subs = <StreamSubscription<Object?>>[];

    void emitIfReady() {
      if (controller.isClosed) return;
      if (goals == null ||
          contributions == null ||
          accounts == null ||
          banks == null) {
        return;
      }
      controller.add(
        _buildSummaries(
          goals: goals!,
          contributions: contributions!,
          accounts: accounts!,
          banks: banks!,
          includeInactive: includeInactive,
        ),
      );
    }

    controller = StreamController<List<SavingsGoalSummary>>(
      onListen: () {
        subs.add(
          _db.select(_db.savingsGoals).watch().listen((d) {
            goals = d;
            emitIfReady();
          }, onError: controller.addError),
        );
        subs.add(
          _db.select(_db.savingsContributions).watch().listen((d) {
            contributions = d;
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

  Future<List<SavingsGoalSummary>> getGoalSummaries({
    bool includeInactive = true,
  }) async {
    final goals = await _db.select(_db.savingsGoals).get();
    final contributions = await _db.select(_db.savingsContributions).get();
    final accounts = await _db.select(_db.accounts).get();
    final banks = await _db.select(_db.banks).get();

    return _buildSummaries(
      goals: goals,
      contributions: contributions,
      accounts: accounts,
      banks: banks,
      includeInactive: includeInactive,
    );
  }

  Future<SavingsGoalSummary?> getGoalSummary(int goalId) async {
    final goal = await (_db.select(
      _db.savingsGoals,
    )..where((g) => g.id.equals(goalId))).getSingleOrNull();
    if (goal == null) return null;

    final contributions = await (_db.select(
      _db.savingsContributions,
    )..where((c) => c.goalId.equals(goalId))).get();
    final accounts = await _db.select(_db.accounts).get();
    final banks = await _db.select(_db.banks).get();

    final list = _buildSummaries(
      goals: [goal],
      contributions: contributions,
      accounts: accounts,
      banks: banks,
      includeInactive: true,
    );
    return list.isEmpty ? null : list.first;
  }

  Stream<List<SavingsContribution>> watchContributions(int goalId) {
    return (_db.select(_db.savingsContributions)
          ..where((c) => c.goalId.equals(goalId))
          ..orderBy([
            (c) => OrderingTerm.desc(c.contributionDate),
            (c) => OrderingTerm.desc(c.id),
          ]))
        .watch();
  }

  Future<List<SavingsContribution>> getContributions(int goalId) {
    return (_db.select(_db.savingsContributions)
          ..where((c) => c.goalId.equals(goalId))
          ..orderBy([
            (c) => OrderingTerm.desc(c.contributionDate),
            (c) => OrderingTerm.desc(c.id),
          ]))
        .get();
  }

  /// Strictly separated per-currency saved totals across goals.
  /// Never sums TRY and USD together.
  /// Excludes `cancelled` goals by default.
  Future<CurrencyTotals> getTotalsByCurrency({
    bool includeCancelled = false,
  }) async {
    final summaries = await getGoalSummaries(includeInactive: true);
    var totals = const CurrencyTotals();
    for (final summary in summaries) {
      if (!includeCancelled && summary.goal.status == 'cancelled') {
        continue;
      }
      totals = totals.add(summary.currency, summary.savedMinor);
    }
    return totals;
  }

  // ---------------------------------------------------------------------------
  // Contributions
  // ---------------------------------------------------------------------------

  /// Records a deposit or withdrawal for a savings goal.
  ///
  /// - Never creates an `expense` or `income` transaction.
  /// - For `virtual` goals, records a `virtual_allocation` with no balance impact.
  /// - For `linked_account` goals, creates an internal transfer via
  ///   [TransactionRepository.addTransfer] inside the same DB transaction.
  Future<int> addContribution({
    required int goalId,
    required int amountMinor,
    required DateTime date,
    String kind = 'deposit',
    int? sourceAccountId,
    String? notes,
  }) async {
    if (amountMinor <= 0) {
      throw const ValidationException(
        'Contribution amount must be greater than zero.',
      );
    }
    if (!_validContributionKinds.contains(kind)) {
      throw ValidationException('Invalid contribution kind: $kind');
    }

    return _db.transaction(() async {
      final goal = await (_db.select(
        _db.savingsGoals,
      )..where((g) => g.id.equals(goalId))).getSingleOrNull();
      if (goal == null) {
        throw ValidationException('Savings goal not found (id=$goalId).');
      }

      final goalCurrency = CurrencyCode.fromCode(goal.currency);

      if (kind == 'withdrawal') {
        final currentSaved = await _computeSavedMinor(goalId);
        if (amountMinor > currentSaved) {
          throw const ValidationException(
            'Withdrawal amount cannot exceed the currently saved amount for this goal.',
          );
        }
      }

      int? transferId;
      String contributionMode;
      final normalizedNotes = _normalizeNullable(notes);

      if (goal.allocationMode == 'virtual') {
        contributionMode = 'virtual_allocation';
      } else if (goal.allocationMode == 'linked_account') {
        final linkedId = goal.linkedAccountId;
        if (linkedId == null) {
          throw const ValidationException(
            'Linked savings goal has no linked account configured.',
          );
        }
        if (sourceAccountId == null) {
          throw const ValidationException(
            'A source/counterparty account is required for linked_account contributions.',
          );
        }
        if (sourceAccountId == linkedId) {
          throw const ValidationException(
            'Source account and linked savings account must be different.',
          );
        }

        await _validateLinkedAccount(linkedId, goalCurrency);
        await _validateLinkedAccount(sourceAccountId, goalCurrency);

        final txSourceId = kind == 'deposit' ? sourceAccountId : linkedId;
        final txDestId = kind == 'deposit' ? linkedId : sourceAccountId;
        final label = kind == 'deposit'
            ? 'Savings deposit: ${goal.name}'
            : 'Savings withdrawal: ${goal.name}';

        transferId = await _txRepo.addTransfer(
          sourceAccountId: txSourceId,
          destinationAccountId: txDestId,
          sourceAmountMinor: amountMinor,
          destinationAmountMinor: amountMinor,
          exchangeRate: 1.0,
          date: date,
          description: label,
          notes: normalizedNotes,
          reference: 'savings_goal:${goal.id}',
        );
        contributionMode = 'linked_transfer';
      } else {
        throw ValidationException(
          'Unsupported goal allocation mode: ${goal.allocationMode}',
        );
      }

      final contributionId = await _db
          .into(_db.savingsContributions)
          .insert(
            SavingsContributionsCompanion.insert(
              goalId: goalId,
              kind: Value(kind),
              amountMinor: amountMinor,
              currency: goalCurrency.code,
              contributionDate: date,
              contributionMode: Value(contributionMode),
              transferId: Value(transferId),
              notes: Value(normalizedNotes),
              createdAt: Value(DateTime.now()),
            ),
          );

      await _syncGoalCompletionStatus(goal);
      return contributionId;
    });
  }

  /// Updates a contribution's amount, date, and/or notes.
  ///
  /// If the contribution is linked to an internal transfer, that transfer is
  /// updated atomically inside the same database transaction.
  Future<void> editContribution({
    required int contributionId,
    required int amountMinor,
    required DateTime date,
    String? notes,
    bool clearNotes = false,
  }) async {
    if (amountMinor <= 0) {
      throw const ValidationException(
        'Contribution amount must be greater than zero.',
      );
    }

    await _db.transaction(() async {
      final existing = await (_db.select(
        _db.savingsContributions,
      )..where((c) => c.id.equals(contributionId))).getSingleOrNull();
      if (existing == null) {
        throw ValidationException(
          'Savings contribution not found (id=$contributionId).',
        );
      }

      final goal = await (_db.select(
        _db.savingsGoals,
      )..where((g) => g.id.equals(existing.goalId))).getSingleOrNull();

      await (_db.update(
        _db.savingsContributions,
      )..where((c) => c.id.equals(contributionId))).write(
        SavingsContributionsCompanion(
          amountMinor: Value(amountMinor),
          contributionDate: Value(date),
          notes: clearNotes
              ? const Value(null)
              : (notes != null
                    ? Value(_normalizeNullable(notes))
                    : const Value.absent()),
        ),
      );

      final linkedTransferId = existing.transferId;
      if (linkedTransferId != null) {
        final tr = await (_db.select(
          _db.transfers,
        )..where((t) => t.id.equals(linkedTransferId))).getSingleOrNull();
        if (tr != null) {
          await _txRepo.updateTransfer(
            id: linkedTransferId,
            sourceAmountMinor: amountMinor,
            destinationAmountMinor: amountMinor,
            exchangeRate: 1.0,
            date: date,
            notes: notes,
            clearNotes: clearNotes,
          );
        }
      }

      if (goal != null) {
        await _syncGoalCompletionStatus(goal);
      }
    });
  }

  /// Deletes a contribution and, if linked to an internal transfer, deletes
  /// that transfer atomically so account balances revert accurately.
  Future<void> deleteContribution(int contributionId) async {
    await _db.transaction(() async {
      final existing = await (_db.select(
        _db.savingsContributions,
      )..where((c) => c.id.equals(contributionId))).getSingleOrNull();
      if (existing == null) {
        throw ValidationException(
          'Savings contribution not found (id=$contributionId).',
        );
      }

      final goalId = existing.goalId;
      final transferId = existing.transferId;

      await (_db.delete(
        _db.savingsContributions,
      )..where((c) => c.id.equals(contributionId))).go();

      if (transferId != null) {
        final tr = await (_db.select(
          _db.transfers,
        )..where((t) => t.id.equals(transferId))).getSingleOrNull();
        if (tr != null) {
          await _txRepo.deleteTransfer(transferId);
        }
      }

      final goal = await (_db.select(
        _db.savingsGoals,
      )..where((g) => g.id.equals(goalId))).getSingleOrNull();
      if (goal != null) {
        await _syncGoalCompletionStatus(goal);
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Internal Helpers
  // ---------------------------------------------------------------------------

  Future<void> _validateLinkedAccount(
    int accountId,
    CurrencyCode expectedCurrency,
  ) async {
    final account = await (_db.select(
      _db.accounts,
    )..where((a) => a.id.equals(accountId))).getSingleOrNull();
    if (account == null) {
      throw ValidationException('Account not found (id=$accountId).');
    }
    if (account.currency != expectedCurrency.code) {
      throw CurrencyMismatchException(
        'Account currency (${account.currency}) does not match goal currency (${expectedCurrency.code}).',
      );
    }
  }

  Future<int> _computeSavedMinor(int goalId) async {
    final rows = await (_db.select(
      _db.savingsContributions,
    )..where((c) => c.goalId.equals(goalId))).get();
    var saved = 0;
    for (final row in rows) {
      if (row.kind == 'withdrawal') {
        saved -= row.amountMinor;
      } else {
        saved += row.amountMinor;
      }
    }
    return saved;
  }

  Future<void> _syncGoalCompletionStatus(SavingsGoal goal) async {
    if (goal.status == 'paused' || goal.status == 'cancelled') {
      return;
    }
    final savedMinor = await _computeSavedMinor(goal.id);
    String? nextStatus;
    if (goal.status == 'active' && savedMinor >= goal.targetAmountMinor) {
      nextStatus = 'completed';
    } else if (goal.status == 'completed' &&
        savedMinor < goal.targetAmountMinor) {
      nextStatus = 'active';
    }
    if (nextStatus != null) {
      await (_db.update(
        _db.savingsGoals,
      )..where((g) => g.id.equals(goal.id))).write(
        SavingsGoalsCompanion(
          status: Value(nextStatus),
          updatedAt: Value(DateTime.now()),
        ),
      );
    }
  }

  List<SavingsGoalSummary> _buildSummaries({
    required List<SavingsGoal> goals,
    required List<SavingsContribution> contributions,
    required List<Account> accounts,
    required List<Bank> banks,
    required bool includeInactive,
  }) {
    final accountMap = {for (final a in accounts) a.id: a};
    final bankMap = {for (final b in banks) b.id: b};

    final savedByGoal = <int, int>{};
    final countByGoal = <int, int>{};
    for (final c in contributions) {
      countByGoal[c.goalId] = (countByGoal[c.goalId] ?? 0) + 1;
      final delta = c.kind == 'withdrawal' ? -c.amountMinor : c.amountMinor;
      savedByGoal[c.goalId] = (savedByGoal[c.goalId] ?? 0) + delta;
    }

    final summaries = <SavingsGoalSummary>[];
    for (final goal in goals) {
      if (!includeInactive && goal.status != 'active') {
        continue;
      }
      final savedMinor = savedByGoal[goal.id] ?? 0;
      final remainingMinor = math.max(0, goal.targetAmountMinor - savedMinor);
      final progressRatio = goal.targetAmountMinor > 0
          ? (savedMinor / goal.targetAmountMinor).clamp(0.0, 1.0)
          : 0.0;
      final linkedAccount = goal.linkedAccountId != null
          ? accountMap[goal.linkedAccountId!]
          : null;
      final linkedBank = linkedAccount != null
          ? bankMap[linkedAccount.bankId]
          : null;

      summaries.add(
        SavingsGoalSummary(
          goal: goal,
          savedMinor: savedMinor,
          remainingMinor: remainingMinor,
          progressRatio: progressRatio,
          linkedAccountName: linkedAccount?.name,
          linkedBankName: linkedBank?.name,
          contributionCount: countByGoal[goal.id] ?? 0,
        ),
      );
    }

    summaries.sort((a, b) {
      final statusRankA = _statusSortRank(a.goal.status);
      final statusRankB = _statusSortRank(b.goal.status);
      if (statusRankA != statusRankB) return statusRankA.compareTo(statusRankB);
      final dateA = a.goal.targetDate;
      final dateB = b.goal.targetDate;
      if (dateA != null && dateB != null) {
        final cmp = dateA.compareTo(dateB);
        if (cmp != 0) return cmp;
      } else if (dateA != null) {
        return -1;
      } else if (dateB != null) {
        return 1;
      }
      return b.goal.id.compareTo(a.goal.id);
    });

    return summaries;
  }

  int _statusSortRank(String status) {
    switch (status) {
      case 'active':
        return 0;
      case 'paused':
        return 1;
      case 'completed':
        return 2;
      case 'cancelled':
        return 3;
      default:
        return 4;
    }
  }

  String? _normalizeNullable(String? value) {
    if (value == null) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
