import '../../../shared/money/money.dart';
import '../../bills/domain/recurring.dart';
import '../../debts/domain/debt.dart';

enum UpcomingKind { bill, income, debt }

/// One thing coming up (or overdue), for the "Coming up" card on the Overview.
class UpcomingItem {
  const UpcomingItem({
    required this.kind,
    required this.title,
    required this.date,
    required this.daysFromToday,
    required this.amount,
    required this.entityId,
  });

  final UpcomingKind kind;
  final String title;
  final DateTime date;

  /// Negative when overdue.
  final int daysFromToday;

  /// What is left to pay (a bill), still expected (income), or the minimum payment (a debt, when known).
  final Money? amount;
  final String entityId;

  bool get isOverdue => daysFromToday < 0;

  /// "due today", "due tomorrow", "due in 3 days", "1 day overdue", "3 days overdue".
  String get whenText {
    final d = daysFromToday;
    if (d == 0) return 'due today';
    if (d == 1) return 'due tomorrow';
    if (d > 1) return 'due in $d days';
    return d == -1 ? '1 day overdue' : '${-d} days overdue';
  }
}

/// What to show under "Coming up": unpaid bills and expected income that are overdue or fall due within [days],
/// and debt payments falling due within [days]. Overdue first (oldest first), then by date. Paid, skipped, paid-off
/// and archived things are left out.
List<UpcomingItem> buildUpcoming({
  required RecurringOverview? recurring,
  required DebtsOverview? debts,
  int days = 14,
  int limit = 5,
}) {
  final items = <UpcomingItem>[];
  if (recurring != null) {
    final today = recurring.today;
    for (final o in recurring.occurrences) {
      if (o.status == OccurrenceStatus.paid ||
          o.status == OccurrenceStatus.skipped) {
        continue;
      }
      final offset = o.dueDate.difference(today).inDays;
      if (offset > days) continue;
      items.add(
        UpcomingItem(
          kind: o.kind == RecurringKind.income
              ? UpcomingKind.income
              : UpcomingKind.bill,
          title: o.name,
          date: o.dueDate,
          daysFromToday: offset,
          amount: o.remaining,
          entityId: o.id,
        ),
      );
    }
  }
  if (debts != null) {
    final today = debts.today;
    for (final d in debts.debts) {
      final next = d.nextDueDate;
      if (d.isArchived || d.isPaidOff || next == null) continue;
      final offset = next.difference(today).inDays;
      if (offset > days) continue;
      items.add(
        UpcomingItem(
          kind: UpcomingKind.debt,
          title: 'Payment on ${d.name}',
          date: next,
          daysFromToday: offset,
          amount: d.minimumPayment,
          entityId: d.id,
        ),
      );
    }
  }
  items.sort((a, b) {
    final byDate = a.date.compareTo(b.date);
    return byDate != 0 ? byDate : a.title.compareTo(b.title);
  });
  return items.take(limit).toList();
}
