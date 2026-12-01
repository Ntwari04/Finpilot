import '../../../shared/money/money.dart';

/// How the money available to a budget is decided.
enum BudgetMode {
  /// Only income that has actually been received this month can be allocated (the default).
  received('received'),

  /// The person types an expected income (a forecast) and allocates against it. Never counted as received.
  planning('planning');

  const BudgetMode(this.dbValue);

  final String dbValue;

  static BudgetMode fromDb(String? value) =>
      value == 'planning' ? BudgetMode.planning : BudgetMode.received;
}

/// A spending category with money set aside for it this month.
class BudgetCategory {
  const BudgetCategory({
    required this.categoryId,
    required this.name,
    required this.allocated,
    required this.spent,
  });

  final String categoryId;
  final String name;
  final Money allocated;

  /// Spending this month, after refunds and reversals. Can be below zero if refunds exceed purchases.
  final Money spent;

  /// What is left of the allocation. Negative when overspent.
  Money get remaining => allocated - spent;
  bool get overspent => spent.amount > allocated.amount;

  /// How much of the allocation is used, from 0 to 1 (more than that is shown as full).
  double get usedFraction {
    if (allocated.amount <= 0) return spent.amount > 0 ? 1 : 0;
    return (spent.amount / allocated.amount).clamp(0.0, 1.0);
  }

  factory BudgetCategory.fromJson(Map<String, dynamic> json) => BudgetCategory(
    categoryId: json['category_id'] as String,
    name: (json['name'] as String?) ?? '',
    allocated: Money(_asInt(json['allocated'])),
    spent: Money(_asInt(json['spent'])),
  );
}

/// Spending in a category that has no allocation this month.
class UnbudgetedSpend {
  const UnbudgetedSpend({
    required this.categoryId,
    required this.name,
    required this.spent,
  });

  final String categoryId;
  final String name;
  final Money spent;

  factory UnbudgetedSpend.fromJson(Map<String, dynamic> json) =>
      UnbudgetedSpend(
        categoryId: json['category_id'] as String,
        name: (json['name'] as String?) ?? '',
        spent: Money(_asInt(json['spent'])),
      );
}

/// One month's budget as the database computes it. The app never works out received income or spending itself.
class BudgetStatus {
  const BudgetStatus({
    required this.month,
    required this.exists,
    required this.mode,
    required this.receivedIncome,
    required this.available,
    required this.allocated,
    required this.unallocated,
    required this.totalSpent,
    required this.uncategorisedSpent,
    required this.categories,
    required this.unbudgeted,
    this.plannedIncome,
  });

  /// The first day of the month.
  final DateTime month;
  final bool exists;
  final BudgetMode mode;

  /// The forecast typed by the person, in planning mode only.
  final Money? plannedIncome;

  /// Income actually received this month (never includes a forecast).
  final Money receivedIncome;

  /// What can be allocated: the received income, or the planned income in planning mode.
  final Money available;
  final Money allocated;

  /// available - allocated. Negative means over-allocated.
  final Money unallocated;
  final Money totalSpent;
  final Money uncategorisedSpent;
  final List<BudgetCategory> categories;
  final List<UnbudgetedSpend> unbudgeted;

  bool get overAllocated => allocated.amount > available.amount;
  bool get isPlanning => mode == BudgetMode.planning;

  factory BudgetStatus.fromJson(Map<String, dynamic> json) => BudgetStatus(
    month: DateTime.parse(json['month'] as String),
    exists: json['exists'] as bool? ?? false,
    mode: BudgetMode.fromDb(json['mode'] as String?),
    plannedIncome: json['planned_income'] == null
        ? null
        : Money(_asInt(json['planned_income'])),
    receivedIncome: Money(_asInt(json['received_income'])),
    available: Money(_asInt(json['available'])),
    allocated: Money(_asInt(json['allocated'])),
    unallocated: Money(_asInt(json['unallocated'])),
    totalSpent: Money(_asInt(json['total_spent'])),
    uncategorisedSpent: Money(_asInt(json['uncategorised_spent'])),
    categories: [
      for (final c in (json['categories'] as List? ?? const []))
        BudgetCategory.fromJson(Map<String, dynamic>.from(c as Map)),
    ],
    unbudgeted: [
      for (final u in (json['unbudgeted'] as List? ?? const []))
        UnbudgetedSpend.fromJson(Map<String, dynamic>.from(u as Map)),
    ],
  );
}

int _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? num.parse(value).toInt();
  return 0;
}

/// The first day of [date]'s month, as a plain date.
DateTime firstOfMonth(DateTime date) => DateTime(date.year, date.month);

abstract class BudgetRepository {
  /// The budget for the month containing [month]. A month with no budget still has a status (all zero).
  Future<BudgetStatus> status(DateTime month);

  /// Sets how much of the month's available money goes to [categoryId]. Zero removes the allocation.
  /// Raising it beyond what is available fails; lowering it never does.
  Future<void> setAllocation({
    required DateTime month,
    required String categoryId,
    required Money amount,
  });

  /// Chooses what the month's available money is. [plannedIncome] is required for planning mode.
  Future<void> setMode({
    required DateTime month,
    required BudgetMode mode,
    Money? plannedIncome,
  });
}
