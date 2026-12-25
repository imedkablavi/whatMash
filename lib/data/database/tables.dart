import 'package:drift/drift.dart';

class Banks extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text().withLength(min: 1, max: 120)();

  /// One of: bank, cash, personal_wallet, other
  TextColumn get type => text().withDefault(const Constant('bank'))();
  TextColumn get colorHex => text().withDefault(const Constant('#0F766E'))();
  TextColumn get iconName =>
      text().withDefault(const Constant('account_balance'))();
  TextColumn get notes => text().nullable()();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

class Accounts extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get bankId => integer().references(Banks, #id)();
  TextColumn get name => text().withLength(min: 1, max: 120)();

  /// One of: current, savings, wallet, cash, credit_card, other
  TextColumn get accountType => text().withDefault(const Constant('current'))();

  /// Strictly TRY or USD
  TextColumn get currency => text().withLength(min: 3, max: 3)();

  /// Minor currency units (kuruş / cents)
  IntColumn get openingBalanceMinor =>
      integer().withDefault(const Constant(0))();

  /// Optional effective anchor date for opening balance (Schema v6)
  DateTimeColumn get openingBalanceDate => dateTime().nullable()();

  /// One of: manual, bank_confirmed, inferred_statement (Schema v6)
  TextColumn get openingBalanceSource =>
      text().withDefault(const Constant('manual'))();

  /// Last reconciliation timestamp (Schema v6)
  DateTimeColumn get lastReconciledAt => dateTime().nullable()();

  /// Latest imported statement balance in minor units (Schema v6)
  IntColumn get lastStatementBalanceMinor => integer().nullable()();

  /// Date of latest imported statement balance (Schema v6)
  DateTimeColumn get lastStatementBalanceDate => dateTime().nullable()();

  /// Archived flag (hidden from active selectors, preserves full history) (Schema v6)
  BoolColumn get isArchived => boolean().withDefault(const Constant(false))();

  /// Optional masked account identifier (e.g. ****5001)
  TextColumn get maskedAccountNumber => text().nullable()();

  /// Optional IBAN or full/partial account identifier (never required)
  TextColumn get accountIdentifier => text().nullable()();
  TextColumn get description => text().nullable()();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

class Categories extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get nameAr => text().withLength(min: 1, max: 100)();
  TextColumn get nameTr => text().withLength(min: 1, max: 100)();
  TextColumn get customName => text().nullable()();

  /// One of: expense, income
  TextColumn get kind => text().withDefault(const Constant('expense'))();
  TextColumn get iconName => text().withDefault(const Constant('category'))();
  TextColumn get colorHex => text().withDefault(const Constant('#0F766E'))();
  TextColumn get description => text().nullable()();
  IntColumn get monthlyBudgetMinor => integer().nullable()();
  TextColumn get budgetCurrency => text().withDefault(const Constant('TRY'))();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  BoolColumn get isArchived => boolean().withDefault(const Constant(false))();
  BoolColumn get isSystem => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

class Transactions extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// One of: income, expense, debt_repayment, debt_collection
  TextColumn get type => text()();
  IntColumn get accountId => integer().references(Accounts, #id)();
  IntColumn get categoryId =>
      integer().nullable().references(Categories, #id)();
  IntColumn get amountMinor => integer()();

  /// Strictly TRY or USD
  TextColumn get currency => text().withLength(min: 3, max: 3)();
  TextColumn get description => text().withDefault(const Constant(''))();
  DateTimeColumn get date => dateTime()();
  TextColumn get notes => text().nullable()();
  TextColumn get reference => text().nullable()();

  /// One of: manual, reminder, sms_suggestion, notification_suggestion, debt_payment
  TextColumn get source => text().withDefault(const Constant('manual'))();
  TextColumn get dedupeKey => text().nullable().unique()();

  /// Traceable void/reversal columns (Schema v6)
  BoolColumn get isVoided => boolean().withDefault(const Constant(false))();
  DateTimeColumn get voidedAt => dateTime().nullable()();
  TextColumn get voidReason => text().nullable()();
  IntColumn get reversalOfTransactionId => integer().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

class Transfers extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get sourceAccountId => integer().references(Accounts, #id)();
  IntColumn get destinationAccountId => integer().references(Accounts, #id)();
  IntColumn get sourceAmountMinor => integer()();
  TextColumn get sourceCurrency => text().withLength(min: 3, max: 3)();
  IntColumn get destinationAmountMinor => integer()();
  TextColumn get destinationCurrency => text().withLength(min: 3, max: 3)();

  /// Required only when sourceCurrency != destinationCurrency
  RealColumn get exchangeRate => real().nullable()();
  TextColumn get description => text().withDefault(const Constant(''))();
  DateTimeColumn get date => dateTime()();
  TextColumn get notes => text().nullable()();
  TextColumn get reference => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

class Debts extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get counterparty => text().withLength(min: 1, max: 140)();
  IntColumn get principalMinor => integer()();
  TextColumn get currency => text().withLength(min: 3, max: 3)();

  /// One of: owed_by_me, owed_to_me
  TextColumn get direction => text()();
  DateTimeColumn get createdDate => dateTime()();
  DateTimeColumn get dueDate => dateTime().nullable()();
  TextColumn get description => text().withDefault(const Constant(''))();
  IntColumn get linkedAccountId =>
      integer().nullable().references(Accounts, #id)();

  /// One of: active, partially_paid, paid, overdue
  TextColumn get status => text().withDefault(const Constant('active'))();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

class DebtInstallments extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get debtId =>
      integer().references(Debts, #id, onDelete: KeyAction.cascade)();
  IntColumn get installmentNumber => integer()();
  IntColumn get amountMinor => integer()();
  IntColumn get paidMinor => integer().withDefault(const Constant(0))();
  DateTimeColumn get dueDate => dateTime()();

  /// One of: pending, partially_paid, paid, overdue
  TextColumn get status => text().withDefault(const Constant('pending'))();
  DateTimeColumn get paidAt => dateTime().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

class DebtPayments extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get debtId =>
      integer().references(Debts, #id, onDelete: KeyAction.cascade)();
  IntColumn get installmentId =>
      integer().nullable().references(DebtInstallments, #id)();
  IntColumn get accountId => integer().nullable().references(Accounts, #id)();
  IntColumn get amountMinor => integer()();
  TextColumn get currency => text().withLength(min: 3, max: 3)();
  DateTimeColumn get paymentDate => dateTime()();

  /// One of: cash_payment, adjustment, settlement
  TextColumn get paymentKind =>
      text().withDefault(const Constant('cash_payment'))();
  IntColumn get cashTransactionId =>
      integer().nullable().references(Transactions, #id)();
  TextColumn get idempotencyKey => text().nullable().unique()();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

class NotificationRules extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// One of: daily, monthly, debt_reminder
  TextColumn get ruleType => text()();
  TextColumn get title => text()();
  IntColumn get hour => integer().withDefault(const Constant(21))();
  IntColumn get minute => integer().withDefault(const Constant(0))();
  IntColumn get dayOfMonth => integer().nullable()();
  IntColumn get daysBeforeDue => integer().nullable()();
  BoolColumn get isEnabled => boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

class MonitoredBankSenders extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// One of: sms, notification
  TextColumn get sourceType => text()();
  TextColumn get senderName => text().withLength(min: 1, max: 120)();
  TextColumn get senderIdentifier => text().withLength(min: 1, max: 200)();
  IntColumn get bankId => integer().nullable().references(Banks, #id)();
  IntColumn get accountId => integer().nullable().references(Accounts, #id)();
  BoolColumn get isEnabled => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

class PendingBankSuggestions extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// One of: sms, notification
  TextColumn get sourceType => text()();
  TextColumn get senderIdentifier => text()();
  IntColumn get senderRuleId =>
      integer().nullable().references(MonitoredBankSenders, #id)();
  IntColumn get bankId => integer().nullable().references(Banks, #id)();
  IntColumn get accountId => integer().nullable().references(Accounts, #id)();

  /// One of: income, expense, unknown
  TextColumn get suggestedDirection =>
      text().withDefault(const Constant('unknown'))();
  IntColumn get amountMinor => integer().nullable()();
  TextColumn get currency => text().nullable()();
  TextColumn get snippet => text()();
  TextColumn get contentHash => text().unique()();
  DateTimeColumn get receivedAt => dateTime()();

  /// One of: pending, approved, rejected
  TextColumn get status => text().withDefault(const Constant('pending'))();
  IntColumn get resolvedTransactionId =>
      integer().nullable().references(Transactions, #id)();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

class AppSettings extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column<Object>> get primaryKey => {key};
}

class DatabaseMigrations extends Table {
  IntColumn get version => integer()();
  TextColumn get description => text()();
  DateTimeColumn get appliedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column<Object>> get primaryKey => {version};
}

// -----------------------------------------------------------------------------
// Schema v2 — Recurring Income, Recurring Expenses, and Subscriptions
// -----------------------------------------------------------------------------

class RecurringIncomeRules extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text().withLength(min: 1, max: 140)();
  IntColumn get amountMinor => integer()();

  /// Strictly TRY or USD
  TextColumn get currency => text().withLength(min: 3, max: 3)();

  /// One of: weekly, biweekly, monthly, custom
  TextColumn get frequency => text()();
  IntColumn get customIntervalDays => integer().nullable()();
  IntColumn get dayOfMonth => integer().nullable()();
  IntColumn get accountId => integer().references(Accounts, #id)();
  IntColumn get categoryId =>
      integer().nullable().references(Categories, #id)();

  /// One of: automatic, confirmation
  TextColumn get recordingMode =>
      text().withDefault(const Constant('confirmation'))();

  /// One of: active, paused, stopped
  TextColumn get status => text().withDefault(const Constant('active'))();
  DateTimeColumn get startDate => dateTime()();
  DateTimeColumn get nextScheduledDate => dateTime()();
  DateTimeColumn get lastGeneratedDate => dateTime().nullable()();
  IntColumn get reminderDaysBefore =>
      integer().withDefault(const Constant(1))();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

class RecurringExpenseRules extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text().withLength(min: 1, max: 140)();
  IntColumn get amountMinor => integer()();

  /// Strictly TRY or USD
  TextColumn get currency => text().withLength(min: 3, max: 3)();

  /// One of: weekly, biweekly, monthly, custom
  TextColumn get frequency => text()();
  IntColumn get customIntervalDays => integer().nullable()();
  IntColumn get dayOfMonth => integer().nullable()();
  IntColumn get accountId => integer().references(Accounts, #id)();
  IntColumn get categoryId =>
      integer().nullable().references(Categories, #id)();

  /// One of: automatic, confirmation
  TextColumn get recordingMode =>
      text().withDefault(const Constant('confirmation'))();

  /// One of: active, paused, stopped
  TextColumn get status => text().withDefault(const Constant('active'))();
  DateTimeColumn get startDate => dateTime()();
  DateTimeColumn get nextScheduledDate => dateTime()();
  DateTimeColumn get lastGeneratedDate => dateTime().nullable()();
  IntColumn get reminderDaysBefore =>
      integer().withDefault(const Constant(1))();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

class RecurringOccurrences extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// One of: income, expense
  TextColumn get ruleKind => text()();
  IntColumn get ruleId => integer()();
  DateTimeColumn get scheduledDate => dateTime()();
  IntColumn get amountMinor => integer()();

  /// Strictly TRY or USD
  TextColumn get currency => text().withLength(min: 3, max: 3)();
  IntColumn get accountId => integer().references(Accounts, #id)();

  /// One of: pending, confirmed, auto_posted, skipped
  TextColumn get status => text().withDefault(const Constant('pending'))();
  IntColumn get transactionId =>
      integer().nullable().references(Transactions, #id)();
  TextColumn get idempotencyKey => text().unique()();
  BoolColumn get isAutoEntry => boolean().withDefault(const Constant(false))();
  DateTimeColumn get resolvedAt => dateTime().nullable()();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

class Subscriptions extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text().withLength(min: 1, max: 140)();
  IntColumn get amountMinor => integer()();

  /// Strictly TRY or USD
  TextColumn get currency => text().withLength(min: 3, max: 3)();

  /// One of: weekly, monthly, quarterly, semiannual, annual, custom
  TextColumn get billingFrequency => text()();
  IntColumn get customIntervalDays => integer().nullable()();
  DateTimeColumn get startDate => dateTime()();
  DateTimeColumn get nextBillingDate => dateTime()();
  DateTimeColumn get cancellationDate => dateTime().nullable()();
  IntColumn get accountId => integer().nullable().references(Accounts, #id)();
  IntColumn get categoryId =>
      integer().nullable().references(Categories, #id)();

  /// One of: active, paused, cancelled
  TextColumn get status => text().withDefault(const Constant('active'))();

  /// One of: confirmation, automatic
  TextColumn get recordingMode =>
      text().withDefault(const Constant('confirmation'))();
  BoolColumn get reminderEnabled =>
      boolean().withDefault(const Constant(true))();
  IntColumn get reminderDaysBefore =>
      integer().withDefault(const Constant(2))();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

class SubscriptionBillingPeriods extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get subscriptionId =>
      integer().references(Subscriptions, #id, onDelete: KeyAction.cascade)();
  DateTimeColumn get periodStart => dateTime()();
  DateTimeColumn get periodEnd => dateTime()();
  DateTimeColumn get dueDate => dateTime()();
  IntColumn get amountMinor => integer()();

  /// Strictly TRY or USD
  TextColumn get currency => text().withLength(min: 3, max: 3)();

  /// One of: upcoming, unpaid, paid, auto_posted, skipped
  TextColumn get status => text().withDefault(const Constant('upcoming'))();
  IntColumn get transactionId =>
      integer().nullable().references(Transactions, #id)();
  TextColumn get idempotencyKey => text().unique()();
  BoolColumn get isAutoEntry => boolean().withDefault(const Constant(false))();
  DateTimeColumn get paidAt => dateTime().nullable()();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

// -----------------------------------------------------------------------------
// Schema v3 — Isolated Multi-Bank Statement Import Staging & Reconciliation
// -----------------------------------------------------------------------------

class StatementImportBatches extends Table {
  IntColumn get id => integer().autoIncrement()();

  /// One of: staging, committed, rolled_back, cancelled
  TextColumn get status => text().withDefault(const Constant('staging'))();
  IntColumn get totalFiles => integer().withDefault(const Constant(0))();
  IntColumn get totalRows => integer().withDefault(const Constant(0))();
  IntColumn get committedRows => integer().withDefault(const Constant(0))();
  IntColumn get skippedRows => integer().withDefault(const Constant(0))();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

class StatementImportFiles extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get batchId => integer().references(
    StatementImportBatches,
    #id,
    onDelete: KeyAction.cascade,
  )();
  TextColumn get fileName => text()();

  /// One of: csv, xlsx, xls, pdf_text, pdf_scanned
  TextColumn get fileFormat => text()();
  TextColumn get fileSha256 => text()();
  IntColumn get selectedBankId => integer().nullable().references(Banks, #id)();
  IntColumn get selectedAccountId =>
      integer().nullable().references(Accounts, #id)();
  TextColumn get selectedCurrency => text().nullable()();
  TextColumn get parserName => text()();
  RealColumn get parserConfidence => real().withDefault(const Constant(0.0))();
  TextColumn get unsupportedFieldsJson =>
      text().withDefault(const Constant('[]'))();
  TextColumn get detectedAccountIdentifier => text().nullable()();

  /// One of: verified, user_confirmed_unverified, conflict, unmapped
  TextColumn get accountIdentityStatus =>
      text().withDefault(const Constant('unmapped'))();
  TextColumn get detectedCurrency => text().nullable()();
  DateTimeColumn get periodStart => dateTime().nullable()();
  DateTimeColumn get periodEnd => dateTime().nullable()();
  IntColumn get reportedOpeningBalanceMinor => integer().nullable()();
  IntColumn get reportedClosingBalanceMinor => integer().nullable()();

  /// One of: explicit_statement, inferred_from_oldest_row, unavailable (Schema v6)
  TextColumn get openingBalanceProvenance => text().nullable()();
  DateTimeColumn get inferredOpeningBalanceDate => dateTime().nullable()();
  IntColumn get chainMismatchCount =>
      integer().withDefault(const Constant(0))();
  DateTimeColumn get rolledBackAt => dateTime().nullable()();
  TextColumn get rawHeadersJson => text().withDefault(const Constant('[]'))();
  TextColumn get columnMappingJson => text().nullable()();
  TextColumn get sectionLabel => text().nullable()();

  /// One of: pending_mapping, analyzed, blocked_conflict, ready, committed, failed
  TextColumn get status =>
      text().withDefault(const Constant('pending_mapping'))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

class StatementImportRows extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get fileId => integer().references(
    StatementImportFiles,
    #id,
    onDelete: KeyAction.cascade,
  )();
  IntColumn get rowIndex => integer()();
  DateTimeColumn get transactionDate => dateTime().nullable()();
  DateTimeColumn get postingDate => dateTime().nullable()();
  TextColumn get rawDescription => text().withDefault(const Constant(''))();
  TextColumn get normalizedDescription =>
      text().withDefault(const Constant(''))();
  TextColumn get referenceId => text().nullable()();
  TextColumn get counterparty => text().nullable()();
  IntColumn get creditMinor => integer().nullable()();
  IntColumn get debitMinor => integer().nullable()();
  TextColumn get currency => text().nullable()();
  IntColumn get runningBalanceMinor => integer().nullable()();
  TextColumn get rawRowJson => text().withDefault(const Constant('{}'))();
  TextColumn get suggestedClassification =>
      text().withDefault(const Constant('unclassified'))();
  TextColumn get userClassification => text().nullable()();
  IntColumn get categoryId =>
      integer().nullable().references(Categories, #id)();

  /// One of: none, exact_reference, fuzzy_candidate
  TextColumn get duplicateStatus =>
      text().withDefault(const Constant('none'))();
  IntColumn get duplicateExistingTxId =>
      integer().nullable().references(Transactions, #id)();

  /// One of: pending, keep_existing, import_separate, exclude_verified_duplicate
  TextColumn get duplicateDecision =>
      text().withDefault(const Constant('pending'))();

  /// One of: none, matched_pair, unmatched_candidate
  TextColumn get transferMatchStatus =>
      text().withDefault(const Constant('none'))();
  IntColumn get matchedCounterpartRowId => integer().nullable()();
  IntColumn get transferDestinationAccountId =>
      integer().nullable().references(Accounts, #id)();
  BoolColumn get isReversalOrCancelled =>
      boolean().withDefault(const Constant(false))();
  BoolColumn get isUncertain => boolean().withDefault(const Constant(false))();
  TextColumn get uncertaintyReason => text().nullable()();

  /// One of: pending, approved, excluded
  TextColumn get approvalStatus =>
      text().withDefault(const Constant('pending'))();
  IntColumn get committedTransactionId =>
      integer().nullable().references(Transactions, #id)();
  IntColumn get committedTransferId =>
      integer().nullable().references(Transfers, #id)();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

class StatementReconciliationResults extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get fileId => integer().references(
    StatementImportFiles,
    #id,
    onDelete: KeyAction.cascade,
  )();
  IntColumn get reportedOpeningMinor => integer().nullable()();
  IntColumn get reportedClosingMinor => integer().nullable()();
  IntColumn get totalCreditsMinor => integer().withDefault(const Constant(0))();
  IntColumn get totalDebitsMinor => integer().withDefault(const Constant(0))();
  IntColumn get expectedClosingMinor => integer().nullable()();
  IntColumn get differenceMinor => integer().nullable()();
  IntColumn get accountPeriodExpectedMinor => integer().nullable()();

  /// One of: reconciled, discrepancy, unavailable, exceptional_override
  TextColumn get status => text().withDefault(const Constant('unavailable'))();
  TextColumn get suspiciousRowIndicesJson =>
      text().withDefault(const Constant('[]'))();
  TextColumn get diagnosticNotes => text().withDefault(const Constant(''))();
  BoolColumn get exceptionalOverrideConfirmed =>
      boolean().withDefault(const Constant(false))();
  TextColumn get exceptionalOverrideReason => text().nullable()();
  DateTimeColumn get computedAt => dateTime().withDefault(currentDateAndTime)();
}

class StatementImportAuditLogs extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get batchId => integer().references(
    StatementImportBatches,
    #id,
    onDelete: KeyAction.cascade,
  )();
  IntColumn get fileId =>
      integer().nullable().references(StatementImportFiles, #id)();
  IntColumn get rowId =>
      integer().nullable().references(StatementImportRows, #id)();
  TextColumn get eventType => text()();
  TextColumn get detailsJson => text().withDefault(const Constant('{}'))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

// -----------------------------------------------------------------------------
// Schema v4 — Todo & Personal Task Management Module (Isolated from Finance)
// -----------------------------------------------------------------------------

class TodoCategories extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get nameAr => text().withLength(min: 1, max: 100)();
  TextColumn get nameTr => text().withLength(min: 1, max: 100)();
  TextColumn get customName => text().nullable()();
  TextColumn get iconName => text().withDefault(const Constant('checklist'))();
  TextColumn get colorHex => text().withDefault(const Constant('#0F766E'))();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  BoolColumn get isArchived => boolean().withDefault(const Constant(false))();
  BoolColumn get isSystem => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

@TableIndex(name: 'idx_todo_tasks_status_due', columns: {#status, #dueDate})
@TableIndex(name: 'idx_todo_tasks_category', columns: {#categoryId})
class TodoTasks extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get title => text().withLength(min: 1, max: 200)();
  TextColumn get description => text().nullable()();
  IntColumn get categoryId => integer().nullable().references(
    TodoCategories,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get customCategory => text().nullable()();

  /// One of: low, medium, high
  TextColumn get priority => text().withDefault(const Constant('medium'))();

  /// One of: pending, in_progress, completed, postponed, cancelled
  TextColumn get status => text().withDefault(const Constant('pending'))();
  DateTimeColumn get dueDate => dateTime().nullable()();
  DateTimeColumn get reminderAt => dateTime().nullable()();
  DateTimeColumn get completedAt => dateTime().nullable()();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

class TodoNotificationSettings extends Table {
  IntColumn get id => integer()();
  BoolColumn get remindersEnabled =>
      boolean().withDefault(const Constant(true))();
  BoolColumn get upcomingEnabled =>
      boolean().withDefault(const Constant(true))();
  IntColumn get upcomingMinutesBefore =>
      integer().withDefault(const Constant(60))();
  BoolColumn get overdueEnabled =>
      boolean().withDefault(const Constant(true))();
  IntColumn get overdueNotifyHour => integer().withDefault(const Constant(9))();
  IntColumn get overdueNotifyMinute =>
      integer().withDefault(const Constant(0))();
  TextColumn get customTemplatesJson =>
      text().withDefault(const Constant('[]'))();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

// -----------------------------------------------------------------------------
// Schema v5 — Product Expansion (Budgets, Calendar, Savings, Receipts, Splits,
// Monthly Review Snapshots)
// -----------------------------------------------------------------------------

@TableIndex(name: 'idx_budgets_active_curr', columns: {#isActive, #currency})
class Budgets extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text().withLength(min: 1, max: 120)();
  IntColumn get categoryId => integer().nullable().references(
    Categories,
    #id,
    onDelete: KeyAction.setNull,
  )();
  IntColumn get accountId => integer().nullable().references(
    Accounts,
    #id,
    onDelete: KeyAction.setNull,
  )();

  /// Strictly 'TRY' or 'USD'
  TextColumn get currency => text().withLength(min: 3, max: 3)();
  IntColumn get limitMinor => integer()();
  IntColumn get warningThresholdPercent =>
      integer().withDefault(const Constant(80))();
  BoolColumn get rolloverEnabled =>
      boolean().withDefault(const Constant(false))();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

@TableIndex(name: 'idx_budget_periods_ym', columns: {#year, #month})
class BudgetPeriods extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get budgetId =>
      integer().references(Budgets, #id, onDelete: KeyAction.cascade)();
  IntColumn get year => integer()();
  IntColumn get month => integer()();
  IntColumn get baseLimitMinor => integer()();
  IntColumn get rolloverMinor => integer().withDefault(const Constant(0))();
  IntColumn get effectiveLimitMinor => integer()();
  DateTimeColumn get alert80SentAt => dateTime().nullable()();
  DateTimeColumn get alert100SentAt => dateTime().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  @override
  List<Set<Column>> get uniqueKeys => [
    {budgetId, year, month},
  ];
}

@TableIndex(name: 'idx_calendar_events_start', columns: {#startAt, #status})
class CalendarEvents extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get title => text().withLength(min: 1, max: 200)();
  TextColumn get description => text().nullable()();

  /// One of: personal, appointment, bill, custom
  TextColumn get eventType => text().withDefault(const Constant('personal'))();
  DateTimeColumn get startAt => dateTime()();
  DateTimeColumn get endAt => dateTime().nullable()();
  BoolColumn get isAllDay => boolean().withDefault(const Constant(false))();

  /// One of: none, daily, weekly, monthly, yearly
  TextColumn get recurrence => text().withDefault(const Constant('none'))();
  IntColumn get anchorDay => integer().nullable()();
  IntColumn get reminderMinutesBefore => integer().nullable()();
  TextColumn get colorHex => text().withDefault(const Constant('#0F766E'))();

  /// One of: active, completed, cancelled
  TextColumn get status => text().withDefault(const Constant('active'))();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

@TableIndex(
  name: 'idx_savings_goals_status_curr',
  columns: {#status, #currency},
)
class SavingsGoals extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text().withLength(min: 1, max: 160)();
  IntColumn get targetAmountMinor => integer()();

  /// Strictly 'TRY' or 'USD'
  TextColumn get currency => text().withLength(min: 3, max: 3)();
  DateTimeColumn get targetDate => dateTime().nullable()();

  /// One of: virtual, linked_account
  TextColumn get allocationMode =>
      text().withDefault(const Constant('virtual'))();
  IntColumn get linkedAccountId => integer().nullable().references(
    Accounts,
    #id,
    onDelete: KeyAction.setNull,
  )();

  /// One of: active, completed, paused, cancelled
  TextColumn get status => text().withDefault(const Constant('active'))();
  TextColumn get iconName => text().withDefault(const Constant('savings'))();
  TextColumn get colorHex => text().withDefault(const Constant('#059669'))();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

@TableIndex(
  name: 'idx_savings_contrib_goal_date',
  columns: {#goalId, #contributionDate},
)
class SavingsContributions extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get goalId =>
      integer().references(SavingsGoals, #id, onDelete: KeyAction.cascade)();

  /// One of: deposit, withdrawal
  TextColumn get kind => text().withDefault(const Constant('deposit'))();
  IntColumn get amountMinor => integer()();

  /// Strictly 'TRY' or 'USD'
  TextColumn get currency => text().withLength(min: 3, max: 3)();
  DateTimeColumn get contributionDate => dateTime()();

  /// One of: virtual_allocation, linked_transfer
  TextColumn get contributionMode =>
      text().withDefault(const Constant('virtual_allocation'))();
  IntColumn get transferId => integer().nullable().references(
    Transfers,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

@TableIndex(name: 'idx_receipts_tx', columns: {#transactionId})
@TableIndex(name: 'idx_receipts_cat_date', columns: {#categoryId, #receiptDate})
class ReceiptAttachments extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get transactionId => integer().nullable().references(
    Transactions,
    #id,
    onDelete: KeyAction.setNull,
  )();
  IntColumn get categoryId => integer().nullable().references(
    Categories,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get fileName => text().withLength(min: 1, max: 255)();
  TextColumn get mimeType => text().withLength(min: 1, max: 120)();

  /// Relative path inside app-private receipts directory.
  TextColumn get relativePath => text().withLength(min: 1, max: 255)();
  TextColumn get thumbnailRelativePath => text().nullable()();
  IntColumn get fileSizeBytes => integer()();
  TextColumn get sha256 => text().withLength(min: 64, max: 64)();
  DateTimeColumn get receiptDate => dateTime().nullable()();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

@TableIndex(name: 'idx_allocations_tx', columns: {#transactionId})
@TableIndex(name: 'idx_allocations_cat', columns: {#categoryId})
class TransactionAllocations extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get transactionId =>
      integer().references(Transactions, #id, onDelete: KeyAction.cascade)();
  IntColumn get categoryId => integer().references(Categories, #id)();
  IntColumn get amountMinor => integer()();

  /// Strictly 'TRY' or 'USD', matching parent transaction currency.
  TextColumn get currency => text().withLength(min: 3, max: 3)();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

class MonthlyReviewSnapshots extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get year => integer()();
  IntColumn get month => integer()();
  TextColumn get payloadJson => text()();
  TextColumn get dataFingerprint => text().withLength(min: 64, max: 64)();
  BoolColumn get isOutdated => boolean().withDefault(const Constant(false))();
  DateTimeColumn get generatedAt =>
      dateTime().withDefault(currentDateAndTime)();

  @override
  List<Set<Column>> get uniqueKeys => [
    {year, month},
  ];
}

// -----------------------------------------------------------------------------
// Schema v6 — Exchange Rates & Secure LAN Diagnostic Audit Logs
// -----------------------------------------------------------------------------

@TableIndex(
  name: 'idx_exchange_rates_pair_pub',
  columns: {#baseCurrency, #quoteCurrency, #publishedDate},
)
class ExchangeRates extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get baseCurrency =>
      text().withLength(min: 3, max: 3).withDefault(const Constant('USD'))();
  TextColumn get quoteCurrency =>
      text().withLength(min: 3, max: 3).withDefault(const Constant('TRY'))();

  /// Exact scaled integer rate: rate * 10000 (e.g. 35.4250 -> 354250)
  IntColumn get rateScaled10000 => integer()();
  IntColumn get buyingRateScaled10000 => integer().nullable()();
  IntColumn get sellingRateScaled10000 => integer().nullable()();

  /// One of: tcmb, manual
  TextColumn get source => text().withDefault(const Constant('tcmb'))();

  /// One of: reference_forex_selling, reference_forex_buying, reference_effective_selling, manual_override
  TextColumn get rateType =>
      text().withDefault(const Constant('reference_forex_selling'))();
  DateTimeColumn get publishedDate => dateTime()();
  DateTimeColumn get fetchedAt => dateTime()();
  BoolColumn get isManualOverride =>
      boolean().withDefault(const Constant(false))();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();
  TextColumn get notes => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

@TableIndex(
  name: 'idx_diag_logs_session_created',
  columns: {#sessionId, #createdAt},
)
class DiagnosticSessionLogs extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get sessionId => text().withLength(min: 1, max: 120)();
  TextColumn get eventType => text().withLength(min: 1, max: 80)();
  TextColumn get clientInfo => text().nullable()();
  TextColumn get toolName => text().nullable()();
  TextColumn get scope => text().withDefault(const Constant('read_only'))();
  TextColumn get detailsJson => text().withDefault(const Constant('{}'))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}
