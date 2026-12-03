import '../../../shared/money/money.dart';

enum ReportKind {
  spending('spending'),
  income('income');

  const ReportKind(this.dbValue);

  final String dbValue;

  static ReportKind fromName(String? name) =>
      name == 'income' ? ReportKind.income : ReportKind.spending;
}

int _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? num.parse(value).toInt();
  return 0;
}

DateTime _month(Object? value) {
  final parts = (value as String).split('-');
  return DateTime(int.parse(parts[0]), int.parse(parts[1]));
}

/// One line of a report: a category (or "Uncategorised") and how much went through it.
class ReportLine {
  const ReportLine({
    required this.categoryId,
    required this.name,
    required this.amount,
    required this.sharePercent,
    required this.entryCount,
  });

  /// Null for money that has no category.
  final String? categoryId;
  final String? name;
  final Money amount;
  final int sharePercent;
  final int entryCount;

  String get displayName => name ?? 'Uncategorised';

  factory ReportLine.fromJson(Map<String, dynamic> json) => ReportLine(
    categoryId: json['category_id'] as String?,
    name: json['name'] as String?,
    amount: Money(_asInt(json['amount'])),
    sharePercent: _asInt(json['share_percent']),
    entryCount: _asInt(json['entry_count']),
  );
}

/// Income and spending for one month, as computed by the database.
class MonthReport {
  const MonthReport({
    required this.month,
    required this.income,
    required this.spent,
    required this.net,
    required this.previousIncome,
    required this.previousSpent,
    required this.spending,
    required this.incomeSources,
  });

  final DateTime month;
  final Money income;
  final Money spent;

  /// Income less spending. Negative when more was spent than received.
  final Money net;
  final Money previousIncome;
  final Money previousSpent;
  final List<ReportLine> spending;
  final List<ReportLine> incomeSources;

  bool get isEmpty => spending.isEmpty && incomeSources.isEmpty;

  /// Spending compared with the month before: positive means more was spent.
  int get spentChange => spent.amount - previousSpent.amount;

  factory MonthReport.fromJson(Map<String, dynamic> json) => MonthReport(
    month: _month(json['month']),
    income: Money(_asInt(json['income'])),
    spent: Money(_asInt(json['spent'])),
    net: Money(_asInt(json['net'])),
    previousIncome: Money(_asInt(json['previous_income'])),
    previousSpent: Money(_asInt(json['previous_spent'])),
    spending: [
      for (final l in (json['spending'] as List? ?? const []))
        ReportLine.fromJson(Map<String, dynamic>.from(l as Map)),
    ],
    incomeSources: [
      for (final l in (json['income_sources'] as List? ?? const []))
        ReportLine.fromJson(Map<String, dynamic>.from(l as Map)),
    ],
  );
}

class TrendPoint {
  const TrendPoint({
    required this.month,
    required this.income,
    required this.spent,
  });

  final DateTime month;
  final Money income;
  final Money spent;

  factory TrendPoint.fromJson(Map<String, dynamic> json) => TrendPoint(
    month: _month(json['month']),
    income: Money(_asInt(json['income'])),
    spent: Money(_asInt(json['spent'])),
  );
}

/// One entry behind a report line.
class ReportEntry {
  const ReportEntry({
    required this.id,
    required this.accountId,
    required this.accountName,
    required this.description,
    required this.transactionType,
    required this.date,
    required this.amount,
  });

  final String id;
  final String accountId;
  final String accountName;
  final String? description;
  final String transactionType;
  final DateTime date;

  /// This entry's contribution to the line. Negative for a refund or reversal of spending.
  final Money amount;

  factory ReportEntry.fromJson(Map<String, dynamic> json) => ReportEntry(
    id: json['id'] as String,
    accountId: json['account_id'] as String,
    accountName: (json['account_name'] as String?) ?? '',
    description: json['description'] as String?,
    transactionType: json['transaction_type'] as String,
    date: DateTime.parse(json['transaction_date'] as String).toLocal(),
    amount: Money(_asInt(json['amount'])),
  );
}

class ReportEntries {
  const ReportEntries({
    required this.total,
    required this.entryCount,
    required this.items,
  });

  final Money total;
  final int entryCount;
  final List<ReportEntry> items;

  /// More entries exist than were loaded.
  bool get truncated => entryCount > items.length;

  factory ReportEntries.fromJson(Map<String, dynamic> json) => ReportEntries(
    total: Money(_asInt(json['total'])),
    entryCount: _asInt(json['entry_count']),
    items: [
      for (final i in (json['items'] as List? ?? const []))
        ReportEntry.fromJson(Map<String, dynamic>.from(i as Map)),
    ],
  );
}

/// The most entries one drill-down loads (the database allows at most this many per page).
const reportEntryLimit = 200;

abstract class ReportsRepository {
  Future<MonthReport> month(DateTime month);

  /// The last [months] months, oldest first, the current month last.
  Future<List<TrendPoint>> trend(int months);

  /// The entries behind one line. A null [categoryId] is the uncategorised line.
  Future<ReportEntries> entries({
    required DateTime month,
    required ReportKind kind,
    required String? categoryId,
  });
}
