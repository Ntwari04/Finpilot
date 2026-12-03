import '../../../shared/money/money.dart';
import '../../bills/domain/recurring.dart' show parseDate;

/// A debt the person owes. The balance is the principal still outstanding: interest and fees are what the
/// lender charged on top, shown separately, and never change the balance.
class Debt {
  const Debt({
    required this.id,
    required this.name,
    required this.startingBalance,
    required this.balance,
    required this.isPaidOff,
    required this.isArchived,
    required this.principalPaid,
    required this.interestPaid,
    required this.feesPaid,
    this.creditor,
    this.minimumPayment,
    this.dueDay,
    this.nextDueDate,
    this.daysUntilDue,
    this.lastPaymentOn,
  });

  final String id;
  final String name;
  final String? creditor;
  final Money startingBalance;

  /// Principal still owed.
  final Money balance;
  final bool isPaidOff;
  final bool isArchived;
  final Money? minimumPayment;

  /// Day of the month the payment falls due (a 31st falls on the last day of a shorter month).
  final int? dueDay;
  final DateTime? nextDueDate;
  final int? daysUntilDue;
  final Money principalPaid;
  final Money interestPaid;
  final Money feesPaid;
  final DateTime? lastPaymentOn;

  /// How much of the starting balance has been paid off, from 0 to 1.
  double get fraction => startingBalance.amount <= 0
      ? 0
      : (principalPaid.amount / startingBalance.amount).clamp(0.0, 1.0);

  /// Whole-number percentage paid off (never rounds up to 100 before the balance is zero).
  int get percent {
    if (isPaidOff) return 100;
    final p = (fraction * 100).floor();
    return p > 99 ? 99 : p;
  }

  factory Debt.fromJson(Map<String, dynamic> json) => Debt(
    id: json['id'] as String,
    name: (json['name'] as String?) ?? '',
    creditor: json['creditor'] as String?,
    startingBalance: Money(_asInt(json['starting_balance'])),
    balance: Money(_asInt(json['balance'])),
    isPaidOff: json['is_paid_off'] as bool? ?? false,
    isArchived: json['is_archived'] as bool? ?? false,
    minimumPayment: json['minimum_payment'] == null
        ? null
        : Money(_asInt(json['minimum_payment'])),
    dueDay: json['due_day'] == null ? null : _asInt(json['due_day']),
    nextDueDate: json['next_due_date'] == null
        ? null
        : parseDate(json['next_due_date'] as String),
    daysUntilDue: json['days_until_due'] == null
        ? null
        : _asInt(json['days_until_due']),
    principalPaid: Money(_asInt(json['principal_paid'])),
    interestPaid: Money(_asInt(json['interest_paid'])),
    feesPaid: Money(_asInt(json['fees_paid'])),
    lastPaymentOn: json['last_payment_on'] == null
        ? null
        : parseDate(json['last_payment_on'] as String),
  );
}

class DebtsOverview {
  const DebtsOverview({required this.today, required this.debts});

  final DateTime today;
  final List<Debt> debts;

  List<Debt> get active => [
    for (final d in debts)
      if (!d.isArchived) d,
  ];

  /// Principal still owed across debts that are not archived.
  Money get totalOwed => Money(active.fold(0, (a, d) => a + d.balance.amount));

  factory DebtsOverview.fromJson(Map<String, dynamic> json) => DebtsOverview(
    today: parseDate(json['today'] as String),
    debts: [
      for (final d in (json['debts'] as List? ?? const []))
        Debt.fromJson(Map<String, dynamic>.from(d as Map)),
    ],
  );
}

/// One payment, split into the part that reduced the debt and what the lender charged on top.
class DebtPayment {
  const DebtPayment({
    required this.id,
    required this.principal,
    required this.interest,
    required this.fee,
    required this.total,
    required this.date,
    required this.counts,
    this.note,
    this.transactionId,
  });

  final String id;
  final Money principal;
  final Money interest;
  final Money fee;
  final Money total;
  final DateTime date;
  final String? note;
  final String? transactionId;

  /// False when the ledger entry was reversed: it stays in the history but no longer counts.
  final bool counts;

  factory DebtPayment.fromJson(Map<String, dynamic> json) => DebtPayment(
    id: json['id'] as String,
    principal: Money(_asInt(json['principal'])),
    interest: Money(_asInt(json['interest'])),
    fee: Money(_asInt(json['fee'])),
    total: Money(_asInt(json['total'])),
    date: parseDate(json['paid_on'] as String),
    note: json['note'] as String?,
    transactionId: json['transaction_id'] as String?,
    counts: json['counts'] as bool? ?? true,
  );
}

int _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? num.parse(value).toInt();
  return 0;
}

abstract class DebtsRepository {
  Future<DebtsOverview> overview();

  Future<List<DebtPayment>> payments(String debtId);

  Future<String> create({
    required String name,
    String? creditor,
    required Money startingBalance,
    Money? minimumPayment,
    int? dueDay,
  });

  Future<void> update({
    required String id,
    required String name,
    String? creditor,
    required Money startingBalance,
    Money? minimumPayment,
    int? dueDay,
  });

  Future<void> setArchived(String id, {required bool archived});

  /// Records a payment as one ledger expense (principal + interest + fees). Retrying with the same
  /// [operationId] records it once.
  Future<void> recordPayment({
    required String operationId,
    required String debtId,
    required String accountId,
    required Money principal,
    required Money interest,
    required Money fee,
    required DateTime date,
    String? note,
  });
}
