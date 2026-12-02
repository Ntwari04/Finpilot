import '../../../shared/money/money.dart';

enum RecurringKind {
  income('income', 'Income'),
  bill('bill', 'Bill');

  const RecurringKind(this.dbValue, this.label);

  final String dbValue;
  final String label;

  static RecurringKind fromDb(String? value) =>
      value == 'income' ? RecurringKind.income : RecurringKind.bill;
}

enum RecurringFrequency {
  weekly('weekly', 'Every week'),
  biweekly('biweekly', 'Every two weeks'),
  monthly('monthly', 'Every month'),
  quarterly('quarterly', 'Every three months'),
  yearly('yearly', 'Every year');

  const RecurringFrequency(this.dbValue, this.label);

  final String dbValue;
  final String label;

  static RecurringFrequency fromDb(String? value) => values.firstWhere(
    (f) => f.dbValue == value,
    orElse: () => RecurringFrequency.monthly,
  );
}

enum RecurringStatus {
  active('active', 'Active'),
  paused('paused', 'Paused'),
  cancelled('cancelled', 'Cancelled');

  const RecurringStatus(this.dbValue, this.label);

  final String dbValue;
  final String label;

  static RecurringStatus fromDb(String? value) => values.firstWhere(
    (s) => s.dbValue == value,
    orElse: () => RecurringStatus.active,
  );
}

/// Where one due date stands. The database decides this; the app only shows it.
enum OccurrenceStatus {
  upcoming('Upcoming'),
  partial('Partly paid'),
  paid('Paid'),
  overdue('Overdue'),
  skipped('Skipped');

  const OccurrenceStatus(this.label);

  final String label;

  static OccurrenceStatus fromDb(String? value) => values.firstWhere(
    (s) => s.name == value,
    orElse: () => OccurrenceStatus.upcoming,
  );
}

/// A schedule: what is expected and how often. It never posts anything by itself.
class RecurringItem {
  const RecurringItem({
    required this.id,
    required this.kind,
    required this.name,
    required this.amount,
    required this.frequency,
    required this.startDate,
    required this.status,
    this.accountId,
    this.categoryId,
    this.nextDue,
  });

  final String id;
  final RecurringKind kind;
  final String name;
  final Money amount;
  final RecurringFrequency frequency;
  final DateTime startDate;
  final RecurringStatus status;
  final String? accountId;
  final String? categoryId;

  /// The next due date of an active schedule.
  final DateTime? nextDue;

  bool get isActive => status == RecurringStatus.active;
  bool get isCancelled => status == RecurringStatus.cancelled;

  factory RecurringItem.fromJson(Map<String, dynamic> json) => RecurringItem(
    id: json['id'] as String,
    kind: RecurringKind.fromDb(json['kind'] as String?),
    name: (json['name'] as String?) ?? '',
    amount: Money(_asInt(json['amount'])),
    frequency: RecurringFrequency.fromDb(json['frequency'] as String?),
    startDate: parseDate(json['start_date'] as String),
    status: RecurringStatus.fromDb(json['status'] as String?),
    accountId: json['account_id'] as String?,
    categoryId: json['category_id'] as String?,
    nextDue: json['next_due'] == null
        ? null
        : parseDate(json['next_due'] as String),
  );
}

/// One due date of a schedule, with how much has been paid towards it.
class RecurringOccurrence {
  const RecurringOccurrence({
    required this.id,
    required this.itemId,
    required this.name,
    required this.kind,
    required this.dueDate,
    required this.expected,
    required this.paid,
    required this.status,
  });

  final String id;
  final String itemId;
  final String name;
  final RecurringKind kind;
  final DateTime dueDate;

  /// What was expected on this date (not rewritten if the schedule changes later).
  final Money expected;
  final Money paid;
  final OccurrenceStatus status;

  /// What is still to pay, never below zero.
  Money get remaining => paid.amount >= expected.amount
      ? Money.zero
      : Money(expected.amount - paid.amount);

  bool get canRecordPayment => status != OccurrenceStatus.skipped;
  bool get canSkip =>
      status != OccurrenceStatus.skipped &&
      status != OccurrenceStatus.paid &&
      paid.amount == 0;
  bool get canReopen => status == OccurrenceStatus.skipped;

  factory RecurringOccurrence.fromJson(Map<String, dynamic> json) =>
      RecurringOccurrence(
        id: json['id'] as String,
        itemId: json['item_id'] as String,
        name: (json['name'] as String?) ?? '',
        kind: RecurringKind.fromDb(json['kind'] as String?),
        dueDate: parseDate(json['due_date'] as String),
        expected: Money(_asInt(json['expected_amount'])),
        paid: Money(_asInt(json['paid_amount'])),
        status: OccurrenceStatus.fromDb(json['status'] as String?),
      );
}

class RecurringOverview {
  const RecurringOverview({
    required this.today,
    required this.items,
    required this.occurrences,
  });

  /// Today's date in the person's time zone, as the database sees it.
  final DateTime today;
  final List<RecurringItem> items;
  final List<RecurringOccurrence> occurrences;

  factory RecurringOverview.fromJson(Map<String, dynamic> json) =>
      RecurringOverview(
        today: parseDate(json['today'] as String),
        items: [
          for (final i in (json['items'] as List? ?? const []))
            RecurringItem.fromJson(Map<String, dynamic>.from(i as Map)),
        ],
        occurrences: [
          for (final o in (json['occurrences'] as List? ?? const []))
            RecurringOccurrence.fromJson(Map<String, dynamic>.from(o as Map)),
        ],
      );
}

/// What the schedules expect in a month. A forecast: never counted as received income.
class MonthSchedule {
  const MonthSchedule({
    required this.month,
    required this.scheduledIncome,
    required this.scheduledBills,
  });

  final DateTime month;
  final Money scheduledIncome;
  final Money scheduledBills;

  bool get isEmpty => scheduledIncome.amount == 0 && scheduledBills.amount == 0;

  factory MonthSchedule.fromJson(Map<String, dynamic> json) => MonthSchedule(
    month: parseDate(json['month'] as String),
    scheduledIncome: Money(_asInt(json['scheduled_income'])),
    scheduledBills: Money(_asInt(json['scheduled_bills'])),
  );
}

/// A plain calendar date from `YYYY-MM-DD` (no time zone is involved).
DateTime parseDate(String value) {
  final parts = value.substring(0, 10).split('-');
  return DateTime(
    int.parse(parts[0]),
    int.parse(parts[1]),
    int.parse(parts[2]),
  );
}

int _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? num.parse(value).toInt();
  return 0;
}

abstract class RecurringRepository {
  Future<RecurringOverview> overview();

  /// What the schedules expect in the month containing [month].
  Future<MonthSchedule> monthSchedule(DateTime month);

  /// Creates a schedule and returns its id.
  Future<String> create({
    required RecurringKind kind,
    required String name,
    required Money amount,
    required RecurringFrequency frequency,
    required DateTime startDate,
    String? accountId,
    String? categoryId,
  });

  /// Changes a schedule. Past due dates keep what was expected then.
  Future<void> update({
    required String id,
    required String name,
    required Money amount,
    required RecurringFrequency frequency,
    required DateTime startDate,
    String? accountId,
    String? categoryId,
  });

  Future<void> setStatus(String id, RecurringStatus status);

  Future<void> setSkipped(String occurrenceId, {required bool skipped});

  /// Records a payment (or receipt) towards an occurrence as an ordinary ledger entry. Retrying with the same
  /// [operationId] records it once.
  Future<void> recordPayment({
    required String operationId,
    required String occurrenceId,
    required String accountId,
    required Money amount,
    required DateTime date,
    String? description,
  });
}
