import '../../../shared/money/money.dart';
import '../../bills/domain/recurring.dart' show parseDate;

/// A savings goal and its progress, as the database computes it. A goal is a plan: money set aside for it is a
/// record kept beside the ledger and never moves money between accounts.
class SavingsGoal {
  const SavingsGoal({
    required this.id,
    required this.name,
    required this.target,
    required this.saved,
    required this.remaining,
    required this.isComplete,
    required this.isOverdue,
    required this.isArchived,
    this.targetDate,
    this.accountId,
    this.daysLeft,
    this.monthlyNeeded,
    this.lastContributionOn,
  });

  final String id;
  final String name;
  final Money target;
  final Money saved;
  final Money remaining;
  final bool isComplete;

  /// The target date has passed and the target has not been reached.
  final bool isOverdue;
  final bool isArchived;
  final DateTime? targetDate;
  final String? accountId;
  final int? daysLeft;

  /// What would have to be set aside each month to reach the target by the date. Null when there is no date, the
  /// goal is complete, or the date has passed.
  final Money? monthlyNeeded;
  final DateTime? lastContributionOn;

  /// How far along the goal is, from 0 to 1.
  double get fraction =>
      target.amount <= 0 ? 0 : (saved.amount / target.amount).clamp(0.0, 1.0);

  /// Whole-number percentage for display (never rounds up to 100 before the goal is reached).
  int get percent {
    if (isComplete) return 100;
    final p = (fraction * 100).floor();
    return p > 99 ? 99 : p;
  }

  factory SavingsGoal.fromJson(Map<String, dynamic> json) => SavingsGoal(
    id: json['id'] as String,
    name: (json['name'] as String?) ?? '',
    target: Money(_asInt(json['target_amount'])),
    saved: Money(_asInt(json['saved'])),
    remaining: Money(_asInt(json['remaining'])),
    isComplete: json['is_complete'] as bool? ?? false,
    isOverdue: json['is_overdue'] as bool? ?? false,
    isArchived: json['is_archived'] as bool? ?? false,
    targetDate: json['target_date'] == null
        ? null
        : parseDate(json['target_date'] as String),
    accountId: json['account_id'] as String?,
    daysLeft: json['days_left'] == null ? null : _asInt(json['days_left']),
    monthlyNeeded: json['monthly_needed'] == null
        ? null
        : Money(_asInt(json['monthly_needed'])),
    lastContributionOn: json['last_contribution_on'] == null
        ? null
        : parseDate(json['last_contribution_on'] as String),
  );
}

class GoalsOverview {
  const GoalsOverview({required this.today, required this.goals});

  final DateTime today;
  final List<SavingsGoal> goals;

  List<SavingsGoal> get active => [
    for (final g in goals)
      if (!g.isArchived) g,
  ];

  factory GoalsOverview.fromJson(Map<String, dynamic> json) => GoalsOverview(
    today: parseDate(json['today'] as String),
    goals: [
      for (final g in (json['goals'] as List? ?? const []))
        SavingsGoal.fromJson(Map<String, dynamic>.from(g as Map)),
    ],
  );
}

enum ContributionKind {
  contribution('contribution'),
  withdrawal('withdrawal');

  const ContributionKind(this.dbValue);

  final String dbValue;

  static ContributionKind fromDb(String? value) => value == 'withdrawal'
      ? ContributionKind.withdrawal
      : ContributionKind.contribution;
}

/// One entry in a goal's history. History is never edited; a mistake is corrected with a withdrawal.
class GoalContribution {
  const GoalContribution({
    required this.id,
    required this.kind,
    required this.amount,
    required this.date,
    required this.counts,
    this.note,
    this.transactionId,
  });

  final String id;
  final ContributionKind kind;
  final Money amount;
  final DateTime date;
  final String? note;

  /// The transfer this was based on, if any.
  final String? transactionId;

  /// False when the transfer it was based on was reversed: it stays in the history but no longer counts.
  final bool counts;

  factory GoalContribution.fromJson(Map<String, dynamic> json) =>
      GoalContribution(
        id: json['id'] as String,
        kind: ContributionKind.fromDb(json['kind'] as String?),
        amount: Money(_asInt(json['amount'])),
        date: parseDate(json['contributed_on'] as String),
        note: json['note'] as String?,
        transactionId: json['transaction_id'] as String?,
        counts: json['counts'] as bool? ?? true,
      );
}

/// A transfer into an account that a contribution can be based on, with how much of it is still free.
class LinkableTransfer {
  const LinkableTransfer({
    required this.transactionId,
    required this.accountName,
    required this.date,
    required this.amount,
    required this.available,
  });

  final String transactionId;
  final String accountName;
  final DateTime date;
  final Money amount;
  final Money available;

  factory LinkableTransfer.fromJson(Map<String, dynamic> json) =>
      LinkableTransfer(
        transactionId: json['transaction_id'] as String,
        accountName: (json['account_name'] as String?) ?? '',
        date: parseDate(json['date'] as String),
        amount: Money(_asInt(json['amount'])),
        available: Money(_asInt(json['available'])),
      );
}

int _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? num.parse(value).toInt();
  return 0;
}

abstract class GoalsRepository {
  Future<GoalsOverview> overview();

  Future<List<GoalContribution>> contributions(String goalId);

  /// Recent transfers into the goal's account (or any account) that still have money not set aside for a goal.
  Future<List<LinkableTransfer>> linkableTransfers(String goalId);

  Future<String> create({
    required String name,
    required Money target,
    DateTime? targetDate,
    String? accountId,
  });

  Future<void> update({
    required String id,
    required String name,
    required Money target,
    DateTime? targetDate,
    String? accountId,
  });

  Future<void> setArchived(String id, {required bool archived});

  /// Sets money aside for a goal, or takes it back out. Retrying with the same [operationId] records it once.
  Future<void> addContribution({
    required String operationId,
    required String goalId,
    required ContributionKind kind,
    required Money amount,
    required DateTime date,
    String? note,
    String? transactionId,
  });
}
