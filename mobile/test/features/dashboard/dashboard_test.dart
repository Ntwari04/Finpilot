import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/bills/domain/recurring.dart';
import 'package:finpilot/features/dashboard/domain/upcoming.dart';
import 'package:finpilot/features/debts/domain/debt.dart';
import 'package:finpilot/features/profile/domain/profile_repository.dart';
import 'package:finpilot/features/transactions/domain/ledger.dart';
import 'package:finpilot/shared/money/money.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fake_ledger.dart';
import '../../support/fakes.dart';
import '../../support/pump_app.dart';

const _user = AuthUser(id: 'user-1', email: 'aline@example.rw');
const _food = Category(
  id: 'cat-food',
  name: 'Food',
  kind: CategoryKind.expense,
);

FakeProfileRepository _onboarded() => FakeProfileRepository(
  profile: const Profile(
    id: 'user-1',
    fullName: 'Aline Uwase',
    onboardingCompleted: true,
  ),
);

DateTime _day(int offset) {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day + offset);
}

final _today = _day(0);

RecurringOccurrence _occ(
  String name,
  int offset, {
  OccurrenceStatus status = OccurrenceStatus.upcoming,
  RecurringKind kind = RecurringKind.bill,
  int expected = 10000,
  int paid = 0,
}) => RecurringOccurrence(
  id: 'occ-$name',
  itemId: 'item-$name',
  name: name,
  kind: kind,
  dueDate: _day(offset),
  expected: Money(expected),
  paid: Money(paid),
  status: status,
);

RecurringOverview _recurring(List<RecurringOccurrence> o) =>
    RecurringOverview(today: _today, items: const [], occurrences: o);

Debt _debt(
  String name, {
  int? dueInDays,
  bool paidOff = false,
  bool archived = false,
  int? minimum,
}) => Debt(
  id: 'debt-$name',
  name: name,
  startingBalance: const Money(100000),
  balance: Money(paidOff ? 0 : 100000),
  isPaidOff: paidOff,
  isArchived: archived,
  principalPaid: Money.zero,
  interestPaid: Money.zero,
  feesPaid: Money.zero,
  minimumPayment: minimum == null ? null : Money(minimum),
  nextDueDate: dueInDays == null ? null : _day(dueInDays),
  daysUntilDue: dueInDays,
);

DebtsOverview _debts(List<Debt> d) => DebtsOverview(today: _today, debts: d);

void main() {
  group('what is coming up', () {
    test('overdue and soon-due things come first, by date', () {
      final items = buildUpcoming(
        recurring: _recurring([
          _occ('Water', 5),
          _occ('Rent', -3, status: OccurrenceStatus.overdue),
          _occ('Internet', 1),
        ]),
        debts: _debts([_debt('Loan', dueInDays: 2)]),
      );
      expect(items.map((i) => i.title), [
        'Rent',
        'Internet',
        'Payment on Loan',
        'Water',
      ]);
      expect(items.first.isOverdue, isTrue);
      expect(items.first.whenText, '3 days overdue');
    });

    test('things further away than two weeks are left out', () {
      final items = buildUpcoming(
        recurring: _recurring([_occ('Soon', 14), _occ('Later', 15)]),
        debts: _debts([
          _debt('Near', dueInDays: 14),
          _debt('Far', dueInDays: 15),
        ]),
      );
      expect(items.map((i) => i.title), ['Payment on Near', 'Soon']);
    });

    test('paid and skipped bills are left out; partly paid ones stay', () {
      final items = buildUpcoming(
        recurring: _recurring([
          _occ('Paid', 1, status: OccurrenceStatus.paid, paid: 10000),
          _occ('Skipped', 1, status: OccurrenceStatus.skipped),
          _occ('Half', 1, status: OccurrenceStatus.partial, paid: 4000),
        ]),
        debts: null,
      );
      expect(items.map((i) => i.title), ['Half']);
      expect(items.single.amount, const Money(6000));
    });

    test('paid-off, archived and undated debts are left out', () {
      final items = buildUpcoming(
        recurring: null,
        debts: _debts([
          _debt('Off', dueInDays: 1, paidOff: true),
          _debt('Archived', dueInDays: 1, archived: true),
          _debt('Undated'),
          _debt('Live', dueInDays: 1, minimum: 5000),
        ]),
      );
      expect(items.map((i) => i.title), ['Payment on Live']);
      expect(items.single.amount, const Money(5000));
    });

    test('at most five are shown, and the words are plain', () {
      final items = buildUpcoming(
        recurring: _recurring([for (var i = 0; i < 8; i++) _occ('B$i', i)]),
        debts: null,
      );
      expect(items, hasLength(5));
      expect(items[0].whenText, 'due today');
      expect(items[1].whenText, 'due tomorrow');
      expect(items[2].whenText, 'due in 2 days');
      expect(
        UpcomingItem(
          kind: UpcomingKind.bill,
          title: 'x',
          date: _day(-1),
          daysFromToday: -1,
          amount: null,
          entityId: 'x',
        ).whenText,
        '1 day overdue',
      );
    });

    test('expected income is included and labelled as income', () {
      final items = buildUpcoming(
        recurring: _recurring([_occ('Salary', 2, kind: RecurringKind.income)]),
        debts: null,
      );
      expect(items.single.kind, UpcomingKind.income);
    });

    test('with nothing loaded there is nothing', () {
      expect(buildUpcoming(recurring: null, debts: null), isEmpty);
    });
  });

  group('the Overview', () {
    Future<LedgerFixture> start(
      WidgetTester tester, {
      void Function(LedgerFixture f)? seed,
    }) async {
      final f = LedgerFixture();
      f.ledger.addAccount('Bank', opening: 500000);
      f.ledger.categoryList = const [_food];
      seed?.call(f);
      await pumpApp(
        tester,
        auth: FakeAuthRepository(initialUser: _user),
        profile: _onboarded(),
        ledger: f,
      );
      return f;
    }

    testWidgets('shows this month: income received, spent and the difference', (
      tester,
    ) async {
      await start(
        tester,
        seed: (f) {
          final month = DateTime(_today.year, _today.month);
          f.budgets.receive(month, 300000);
          f.budgets.spend(month, 'cat-food', 120000);
        },
      );
      expect(find.text('This month'), findsOneWidget);
      expect(find.text('RWF 300,000'), findsOneWidget);
      expect(find.text('RWF 120,000'), findsOneWidget);
      expect(find.text('Received less spent'), findsOneWidget);
      expect(find.text('RWF 180,000'), findsOneWidget);
    });

    testWidgets('says plainly when spending is more than income', (
      tester,
    ) async {
      await start(
        tester,
        seed: (f) {
          final month = DateTime(_today.year, _today.month);
          f.budgets.receive(month, 50000);
          f.budgets.spend(month, 'cat-food', 80000);
        },
      );
      expect(find.text('Spent more than received'), findsOneWidget);
      expect(find.text('RWF 30,000'), findsOneWidget);
    });

    testWidgets('with nothing due it says so', (tester) async {
      await start(tester);
      expect(find.text('Coming up'), findsOneWidget);
      expect(
        find.text('Nothing is due in the next two weeks.'),
        findsOneWidget,
      );
    });

    testWidgets('lists what is overdue and due soon, in words', (tester) async {
      await start(
        tester,
        seed: (f) {
          f.recurring.seed(
            name: 'Rent',
            amount: 80000,
            due: _day(-2),
            categoryId: 'cat-food',
          );
          f.recurring.seed(
            name: 'Water',
            amount: 5000,
            due: _day(3),
            categoryId: 'cat-food',
          );
          f.debts.seed(
            name: 'Bank loan',
            balance: 300000,
            minimum: 30000,
            dueDay: _day(5).day,
          );
        },
      );
      expect(find.text('Rent'), findsOneWidget);
      expect(find.textContaining('2 days overdue'), findsOneWidget);
      expect(find.text('Water'), findsOneWidget);
      expect(find.textContaining('due in 3 days'), findsOneWidget);
      expect(find.text('Payment on Bank loan'), findsOneWidget);
      expect(find.textContaining('Minimum RWF 30,000'), findsOneWidget);
    });

    testWidgets('tapping a bill opens the bills and a debt opens the debt', (
      tester,
    ) async {
      await start(
        tester,
        seed: (f) {
          f.recurring.seed(
            name: 'Rent',
            amount: 80000,
            due: _day(1),
            categoryId: 'cat-food',
          );
          f.debts.seed(name: 'Bank loan', balance: 300000, dueDay: _day(2).day);
        },
      );
      await tester.tap(find.text('Payment on Bank loan'));
      await tester.pumpAndSettle();
      expect(find.text('Record payment'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rent'));
      await tester.pumpAndSettle();
      expect(find.text('Bills and regular income'), findsOneWidget);
    });

    testWidgets('summarises goals, debts and unread reminders', (tester) async {
      await start(
        tester,
        seed: (f) {
          f.goals.seed(name: 'Phone', target: 300000, saved: 100000);
          f.debts.seed(name: 'Loan', balance: 200000);
          f.notifications.add(title: 'Rent is due in 2 days');
        },
      );
      expect(
        find.text('1 goal: RWF 100,000 set aside of RWF 300,000.'),
        findsOneWidget,
      );
      expect(find.text('1 debt: RWF 200,000 still owed.'), findsOneWidget);
      expect(find.text('1 reminder is unread.'), findsOneWidget);
    });

    testWidgets('shows no empty summary when there are no goals or debts', (
      tester,
    ) async {
      await start(tester);
      expect(find.text('Savings goals'), findsNothing);
      expect(find.text('Debts'), findsNothing);
      expect(find.textContaining('unread'), findsNothing);
    });

    testWidgets('one card failing does not hide the others', (tester) async {
      await start(
        tester,
        seed: (f) {
          f.budgets.failStatus = true;
          f.recurring.seed(
            name: 'Rent',
            amount: 80000,
            due: _day(1),
            categoryId: 'cat-food',
          );
        },
      );
      expect(find.text('This month could not be loaded.'), findsOneWidget);
      expect(find.text('Rent'), findsOneWidget);
      expect(find.text('Total across 1 account'), findsOneWidget);
    });

    testWidgets('if only the debts fail, bills still show with a note', (
      tester,
    ) async {
      await start(
        tester,
        seed: (f) {
          f.debts.failOverview = true;
          f.recurring.seed(
            name: 'Rent',
            amount: 80000,
            due: _day(1),
            categoryId: 'cat-food',
          );
        },
      );
      expect(find.text('Rent'), findsOneWidget);
      expect(find.text('Some of this could not be loaded.'), findsOneWidget);
      expect(
        find.text('Bills and payments could not be loaded.'),
        findsNothing,
      );
    });

    testWidgets('if both fail the card says so and can be retried', (
      tester,
    ) async {
      final f = await start(
        tester,
        seed: (f) {
          f.debts.failOverview = true;
          f.recurring.failOverview = true;
        },
      );
      expect(
        find.text('Bills and payments could not be loaded.'),
        findsOneWidget,
      );
      f.debts.failOverview = false;
      f.recurring.failOverview = false;
      await tester.tap(
        find.descendant(
          of: find.widgetWithText(
            Card,
            'Bills and payments could not be loaded.',
          ),
          matching: find.text('Try again'),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('Nothing is due in the next two weeks.'),
        findsOneWidget,
      );
    });

    testWidgets('the month card can be retried', (tester) async {
      final f = await start(tester, seed: (f) => f.budgets.failStatus = true);
      f.budgets.failStatus = false;
      await tester.tap(
        find.descendant(
          of: find.widgetWithText(Card, 'This month could not be loaded.'),
          matching: find.text('Try again'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Income received'), findsOneWidget);
    });

    testWidgets('with no accounts there are no cards, only the prompt', (
      tester,
    ) async {
      final f = LedgerFixture();
      await pumpApp(
        tester,
        auth: FakeAuthRepository(initialUser: _user),
        profile: _onboarded(),
        ledger: f,
      );
      expect(find.text('Add an account'), findsOneWidget);
      expect(find.text('Coming up'), findsNothing);
      expect(find.text('This month'), findsNothing);
    });
  });
}
