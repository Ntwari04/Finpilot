import 'package:finpilot/core/errors/data_failure.dart';
import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/bills/domain/recurring.dart';
import 'package:finpilot/features/profile/domain/profile_repository.dart';
import 'package:finpilot/features/transactions/domain/ledger.dart';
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
const _housing = Category(
  id: 'cat-housing',
  name: 'Housing',
  kind: CategoryKind.expense,
);
const _salary = Category(
  id: 'cat-salary',
  name: 'Salary',
  kind: CategoryKind.income,
);

FakeProfileRepository _onboarded({DateTime? deletion}) => FakeProfileRepository(
  profile: Profile(
    id: 'user-1',
    fullName: 'Aline Uwase',
    onboardingCompleted: true,
    deletionScheduledFor: deletion,
  ),
);

DateTime _day(int offset) {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day + offset);
}

/// Opens the app on the Bills screen: Plan tab, then the "Bills and regular income" card.
Future<LedgerFixture> _start(
  WidgetTester tester, {
  void Function(LedgerFixture f, String bankId, String cashId)? seed,
  FakeProfileRepository? profile,
  bool openBills = true,
}) async {
  final f = LedgerFixture();
  final bank = f.ledger.addAccount('Bank', opening: 500000);
  final cash = f.ledger.addAccount('Cash', opening: 20000);
  f.ledger.categoryList = const [_food, _housing, _salary];
  seed?.call(f, bank, cash);
  await pumpApp(
    tester,
    auth: FakeAuthRepository(initialUser: _user),
    profile: profile ?? _onboarded(),
    ledger: f,
  );
  if (openBills) {
    await openTab(tester, 'Plan');
    await tester.tap(find.text('Bills and regular income'));
    await tester.pumpAndSettle();
  }
  return f;
}

Finder _dialogField() => find.descendant(
  of: find.byType(AlertDialog),
  matching: find.byType(TextFormField).first,
);

void main() {
  group('the plan links to bills', () {
    testWidgets('an empty month says nothing is scheduled', (tester) async {
      await _start(tester, openBills: false);
      await openTab(tester, 'Plan');
      expect(find.text('Bills and regular income'), findsOneWidget);
      expect(
        find.textContaining('Nothing scheduled this month'),
        findsOneWidget,
      );
    });

    testWidgets('it shows what the schedules expect, as a forecast', (
      tester,
    ) async {
      await _start(
        tester,
        openBills: false,
        seed: (f, _, _) {
          final due = DateTime(DateTime.now().year, DateTime.now().month, 28);
          f.recurring
            ..seed(name: 'Rent', amount: 80000, due: due)
            ..seed(
              name: 'Salary',
              amount: 300000,
              due: due,
              kind: RecurringKind.income,
            );
        },
      );
      await openTab(tester, 'Plan');
      expect(
        find.textContaining(
          'Expected this month: income RWF 300,000, bills RWF 80,000',
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining('A forecast, not money received'),
        findsOneWidget,
      );
      expect(find.text('Received this month'), findsOneWidget);
      expect(
        find.text('RWF 0'),
        findsWidgets,
        reason: 'received income is untouched by schedules',
      );
    });

    testWidgets('planning offers to use the scheduled income', (tester) async {
      await _start(
        tester,
        openBills: false,
        seed: (f, _, _) => f.recurring.seed(
          name: 'Salary',
          amount: 300000,
          due: DateTime(DateTime.now().year, DateTime.now().month, 28),
          kind: RecurringKind.income,
        ),
      );
      await openTab(tester, 'Plan');
      await tester.tap(find.text('Plan with expected income'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Use RWF 300,000 from your schedules'));
      await tester.pumpAndSettle();
      expect(find.text('300000'), findsOneWidget);
    });

    testWidgets('the card opens the Bills screen', (tester) async {
      await _start(tester);
      expect(find.text('Bills and regular income'), findsOneWidget);
      expect(find.text('Add schedule'), findsOneWidget);
    });
  });

  group('the Bills screen', () {
    testWidgets('with nothing set up, it explains what a schedule is', (
      tester,
    ) async {
      await _start(tester);
      expect(find.textContaining('No schedules yet'), findsOneWidget);
      expect(
        find.textContaining('nothing is recorded until you say it was paid'),
        findsOneWidget,
      );
    });

    testWidgets('overdue, upcoming and settled items are grouped, in words', (
      tester,
    ) async {
      await _start(
        tester,
        seed: (f, _, _) {
          f.recurring
            ..seed(name: 'Electricity', amount: 12000, due: _day(-3))
            ..seed(name: 'Rent', amount: 80000, due: _day(1))
            ..seed(name: 'Water', amount: 5000, due: _day(0))
            ..seed(name: 'Internet', amount: 20000, due: _day(10), paid: 20000)
            ..seed(name: 'Gym', amount: 9000, due: _day(5), skipped: true);
        },
      );

      expect(
        find.text('Overdue'),
        findsNWidgets(2),
        reason: 'the section and the item',
      );
      expect(find.textContaining('3 days overdue'), findsOneWidget);
      expect(find.text('Coming up'), findsOneWidget);
      expect(find.textContaining('Due tomorrow'), findsOneWidget);
      expect(find.textContaining('Due today'), findsOneWidget);
      expect(find.text('Paid or skipped'), findsOneWidget);
      expect(find.text('Paid'), findsOneWidget);
      expect(find.text('Skipped'), findsOneWidget);
      expect(find.text('Schedules'), findsOneWidget);
    });

    testWidgets('a partly paid bill says how much of it is paid', (
      tester,
    ) async {
      await _start(
        tester,
        seed: (f, _, _) => f.recurring.seed(
          name: 'Rent',
          amount: 80000,
          due: _day(4),
          paid: 30000,
        ),
      );
      expect(
        find.textContaining('RWF 30,000 paid of RWF 80,000'),
        findsOneWidget,
      );
      expect(find.text('Partly paid'), findsOneWidget);
    });

    testWidgets('income is described as received, not paid', (tester) async {
      await _start(
        tester,
        seed: (f, _, _) => f.recurring.seed(
          name: 'Salary',
          amount: 300000,
          due: _day(2),
          kind: RecurringKind.income,
          paid: 100000,
        ),
      );
      expect(
        find.textContaining('RWF 100,000 received of RWF 300,000'),
        findsOneWidget,
      );
    });

    testWidgets('a schedule row shows how often and the next date', (
      tester,
    ) async {
      await _start(
        tester,
        seed: (f, _, _) => f.recurring.seed(
          name: 'Rent',
          amount: 80000,
          due: _day(6),
          frequency: RecurringFrequency.quarterly,
        ),
      );
      expect(find.textContaining('Every three months · next'), findsOneWidget);
    });

    testWidgets('a list that cannot be loaded offers a retry', (tester) async {
      final f = await _start(tester);
      f.recurring.failOverview = true;
      await tester.drag(find.byType(ListView), const Offset(0, 400));
      await tester.pumpAndSettle();
      expect(find.text('Bills could not be loaded.'), findsOneWidget);

      f.recurring.failOverview = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('Bills could not be loaded.'), findsNothing);
    });
  });

  group('recording a payment', () {
    Future<LedgerFixture> rentDue(WidgetTester tester, {int paid = 0}) =>
        _start(
          tester,
          seed: (f, bank, cash) {
            f.recurring.seed(
              name: 'Rent',
              amount: 80000,
              due: _day(3),
              accountId: cash,
              categoryId: 'cat-housing',
              paid: paid,
            );
          },
        );

    Future<void> openRent(WidgetTester tester) async {
      await tester.tap(find.text('Rent').first);
      await tester.pumpAndSettle();
    }

    testWidgets('the sheet shows the amounts and offers payment or skipping', (
      tester,
    ) async {
      await rentDue(tester, paid: 30000);
      await openRent(tester);

      expect(find.text('Expected'), findsOneWidget);
      expect(find.text('Paid so far'), findsOneWidget);
      expect(find.text('Still to pay'), findsOneWidget);
      expect(find.text('RWF 50,000'), findsOneWidget);
      expect(find.text('Record payment'), findsOneWidget);
      expect(
        find.text('Skip this one'),
        findsNothing,
        reason: 'a payment was recorded',
      );
      expect(
        find.textContaining('reverse that entry in Activity'),
        findsOneWidget,
      );
    });

    testWidgets(
      'paying in full posts an expense in the bill\'s category and settles it',
      (tester) async {
        final f = await rentDue(tester);
        await openRent(tester);
        await tester.tap(find.text('Record payment'));
        await tester.pumpAndSettle();

        expect(find.byType(AlertDialog), findsOneWidget);
        expect(
          tester.widget<TextFormField>(_dialogField()).controller!.text,
          '80000',
          reason: 'defaults to what is still to pay',
        );
        await tester.tap(find.widgetWithText(FilledButton, 'Save'));
        await tester.pumpAndSettle();

        final call = f.recurring.paymentCalls.single;
        expect(call.amount, 80000);
        expect(
          call.accountId,
          f.ledger.accounts().firstWhere((a) => a.name == 'Cash').id,
          reason: 'the bill\'s usual account',
        );
        final posted = f.ledger.postCalls.single;
        expect(posted.type, TransactionType.expense);
        expect(posted.categoryId, 'cat-housing');
        expect(posted.description, 'Rent');
        expect(find.text('Payment recorded.'), findsOneWidget);
        expect(find.text('Paid'), findsOneWidget);
        expect(
          f.ledger.balanceOf(call.accountId),
          20000 - 80000,
          reason: 'the cash account is now overdrawn, which is allowed',
        );
      },
    );

    testWidgets(
      'after a partial payment the amount defaults to what is still to pay',
      (tester) async {
        await rentDue(tester, paid: 30000);
        await openRent(tester);
        await tester.tap(find.text('Record payment'));
        await tester.pumpAndSettle();

        expect(
          tester.widget<TextFormField>(_dialogField()).controller!.text,
          '50000',
        );
        expect(find.textContaining('RWF 30,000 already paid'), findsOneWidget);
      },
    );

    testWidgets('a smaller amount leaves the bill partly paid', (tester) async {
      final f = await rentDue(tester);
      await openRent(tester);
      await tester.tap(find.text('Record payment'));
      await tester.pumpAndSettle();

      await tester.enterText(_dialogField(), '30,000');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();

      expect(f.recurring.paidOn('Rent'), 30000);
      expect(find.text('Partly paid'), findsOneWidget);
      expect(
        find.textContaining('RWF 30,000 paid of RWF 80,000'),
        findsOneWidget,
      );
    });

    testWidgets('the account, date and note can be chosen', (tester) async {
      final f = await rentDue(tester);
      await openRent(tester);
      await tester.tap(find.text('Record payment'));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Bank').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(TextFormField, 'Note (optional)'),
        ),
        'December rent',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();

      expect(
        f.recurring.paymentCalls.single.accountId,
        f.ledger.accounts().firstWhere((a) => a.name == 'Bank').id,
      );
      expect(f.ledger.postCalls.single.description, 'December rent');
    });

    testWidgets(
      'a zero, decimal or non-numeric amount is refused before anything is sent',
      (tester) async {
        final f = await rentDue(tester);
        await openRent(tester);
        await tester.tap(find.text('Record payment'));
        await tester.pumpAndSettle();

        for (final bad in ['', '0', '12.5', 'abc', '-5']) {
          await tester.enterText(_dialogField(), bad);
          await tester.tap(find.widgetWithText(FilledButton, 'Save'));
          await tester.pumpAndSettle();
          expect(
            find.textContaining(
              RegExp('Enter a whole amount|greater than zero'),
            ),
            findsOneWidget,
            reason: 'input "$bad"',
          );
        }
        expect(f.recurring.paymentCalls, isEmpty);
      },
    );

    testWidgets(
      'a failed save keeps the form open and a retry records it once',
      (tester) async {
        final f = await rentDue(tester);
        f.ledger.failWrites = true;
        await openRent(tester);
        await tester.tap(find.text('Record payment'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Save'));
        await tester.pumpAndSettle();

        expect(find.textContaining('Cannot reach FinPilot'), findsOneWidget);
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(f.recurring.paidOn('Rent'), 0);

        f.ledger.failWrites = false;
        await tester.tap(find.widgetWithText(FilledButton, 'Save'));
        await tester.pumpAndSettle();

        expect(
          f.recurring.paymentCalls.map((c) => c.operationId).toSet().length,
          1,
          reason: 'the same operation id was sent each time',
        );
        expect(f.recurring.paidOn('Rent'), 80000);
        expect(
          f.ledger
              .accounts()
              .firstWhere((a) => a.name == 'Cash')
              .balance
              .amount,
          20000 - 80000,
          reason: 'but it was debited once',
        );
      },
    );

    testWidgets('income says "received" and posts income', (tester) async {
      final f = await _start(
        tester,
        seed: (f, bank, _) => f.recurring.seed(
          name: 'Salary',
          amount: 300000,
          due: _day(2),
          kind: RecurringKind.income,
          accountId: bank,
          categoryId: 'cat-salary',
        ),
      );
      await tester.tap(find.text('Salary').first);
      await tester.pumpAndSettle();
      expect(find.text('Still to receive'), findsOneWidget);
      await tester.tap(find.text('Record money received'));
      await tester.pumpAndSettle();
      expect(find.text('Received into'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();

      expect(f.ledger.postCalls.single.type, TransactionType.income);
      expect(find.text('Money received recorded.'), findsOneWidget);
    });

    testWidgets('the activity list and balances follow a payment', (
      tester,
    ) async {
      final f = await rentDue(tester);
      await openRent(tester);
      await tester.tap(find.text('Record payment'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(f.ledger.postCalls, hasLength(1));
    });
  });

  group('skipping', () {
    testWidgets('an untouched due date can be skipped and brought back', (
      tester,
    ) async {
      final f = await _start(
        tester,
        seed: (f, _, _) =>
            f.recurring.seed(name: 'Gym', amount: 9000, due: _day(5)),
      );
      await tester.tap(find.text('Gym').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Skip this one'));
      await tester.pumpAndSettle();

      expect(f.recurring.skipCalls.single.skipped, isTrue);
      expect(find.text('Skipped this one.'), findsOneWidget);
      expect(find.text('Skipped'), findsOneWidget);

      await tester.tap(find.widgetWithText(ListTile, 'Gym').last);
      await tester.pumpAndSettle();
      expect(
        find.text('Record payment'),
        findsNothing,
        reason: 'a skipped one cannot be paid',
      );
      await tester.tap(find.text('Bring it back'));
      await tester.pumpAndSettle();
      expect(f.recurring.skipCalls.last.skipped, isFalse);
      expect(find.text('Upcoming'), findsOneWidget);
    });

    testWidgets('a failure to skip is reported', (tester) async {
      final f = await _start(
        tester,
        seed: (f, _, _) =>
            f.recurring.seed(name: 'Gym', amount: 9000, due: _day(5)),
      );
      f.ledger.nextWriteFailure = const DataFailure(
        DataFailureCode.conflict,
        'A payment has been recorded for this one, so it cannot be skipped.',
      );
      await tester.tap(find.text('Gym').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Skip this one'));
      await tester.pumpAndSettle();

      expect(find.textContaining('cannot be skipped'), findsOneWidget);
    });
  });

  group('adding and changing a schedule', () {
    testWidgets('a bill is created with its details, and appears in the list', (
      tester,
    ) async {
      final f = await _start(tester);
      await tester.tap(find.text('Add schedule'));
      await tester.pumpAndSettle();

      await tester.enterText(field('Name, for example Rent'), '  Rent  ');
      await tester.enterText(field('Expected amount (RWF)'), '80,000');
      await tester.tap(find.widgetWithText(FilledButton, 'Add schedule'));
      await tester.pumpAndSettle();

      expect(f.recurring.createCalls, ['  Rent  '.trim()]);
      expect(f.recurring.amountOf('Rent'), 80000);
      expect(
        find.text('Bills and regular income'),
        findsWidgets,
        reason: 'back on the Bills screen',
      );
      expect(find.text('Rent'), findsWidgets);
    });

    testWidgets(
      'a blank name and a bad amount are refused before anything is sent',
      (tester) async {
        final f = await _start(tester);
        await tester.tap(find.text('Add schedule'));
        await tester.pumpAndSettle();

        await tester.tap(find.widgetWithText(FilledButton, 'Add schedule'));
        await tester.pumpAndSettle();
        expect(find.text('Enter a name.'), findsOneWidget);
        expect(find.textContaining('Enter a whole amount'), findsOneWidget);

        await tester.enterText(field('Name, for example Rent'), 'Rent');
        await tester.enterText(field('Expected amount (RWF)'), '0');
        await tester.tap(find.widgetWithText(FilledButton, 'Add schedule'));
        await tester.pumpAndSettle();
        expect(find.textContaining('greater than zero'), findsOneWidget);
        expect(f.recurring.createCalls, isEmpty);
      },
    );

    testWidgets('a server refusal is shown on the form', (tester) async {
      final f = await _start(tester);
      f.ledger.nextWriteFailure = const DataFailure(
        DataFailureCode.validation,
        'You have reached the limit of 200 schedules. Cancel one you no longer need.',
      );
      await tester.tap(find.text('Add schedule'));
      await tester.pumpAndSettle();
      await tester.enterText(field('Name, for example Rent'), 'Rent');
      await tester.enterText(field('Expected amount (RWF)'), '1000');
      await tester.tap(find.widgetWithText(FilledButton, 'Add schedule'));
      await tester.pumpAndSettle();

      expect(find.textContaining('limit of 200 schedules'), findsOneWidget);
      expect(
        find.widgetWithText(FilledButton, 'Add schedule'),
        findsOneWidget,
        reason: 'still on the form',
      );
    });

    testWidgets(
      'categories offered match the kind: spending for bills, income for income',
      (tester) async {
        await _start(tester);
        await tester.tap(find.text('Add schedule'));
        await tester.pumpAndSettle();

        await tester.tap(
          find.widgetWithText(
            DropdownButtonFormField<String?>,
            'Category (optional)',
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Food'), findsWidgets);
        expect(find.text('Salary'), findsNothing);
        await tester.tap(find.text('No category').last);
        await tester.pumpAndSettle();

        await tester.tap(find.text('Income'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.widgetWithText(
            DropdownButtonFormField<String?>,
            'Category (optional)',
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Salary'), findsWidgets);
        expect(find.text('Food'), findsNothing);
      },
    );

    testWidgets('editing shows the saved values and saves a change', (
      tester,
    ) async {
      final f = await _start(
        tester,
        seed: (f, _, _) =>
            f.recurring.seed(name: 'Rent', amount: 80000, due: _day(6)),
      );
      await tester.tap(find.widgetWithText(ListTile, 'Rent').last);
      await tester.pumpAndSettle();

      expect(find.text('Edit schedule'), findsOneWidget);
      expect(
        tester
            .widget<TextFormField>(field('Expected amount (RWF)'))
            .controller!
            .text,
        '80000',
      );
      expect(
        find.textContaining('Changes apply to due dates that are still ahead'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<SegmentedButton<RecurringKind>>(
              find.byType(SegmentedButton<RecurringKind>),
            )
            .onSelectionChanged,
        isNull,
        reason: 'the kind cannot change',
      );

      await tester.enterText(field('Expected amount (RWF)'), '90,000');
      await tester.tap(find.widgetWithText(FilledButton, 'Save changes'));
      await tester.pumpAndSettle();

      expect(f.recurring.amountOf('Rent'), 90000);
      expect(find.text('RWF 90,000'), findsWidgets);
    });

    testWidgets('pausing and resuming', (tester) async {
      final f = await _start(
        tester,
        seed: (f, _, _) =>
            f.recurring.seed(name: 'Rent', amount: 80000, due: _day(6)),
      );
      await tester.tap(find.widgetWithText(ListTile, 'Rent').last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Pause'));
      await tester.tap(find.text('Pause'));
      await tester.pumpAndSettle();

      expect(f.recurring.statusOf('Rent'), RecurringStatus.paused);
      expect(find.textContaining('Paused'), findsWidgets);

      await tester.tap(find.widgetWithText(ListTile, 'Rent').last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Resume'));
      await tester.tap(find.text('Resume'));
      await tester.pumpAndSettle();
      expect(f.recurring.statusOf('Rent'), RecurringStatus.active);
    });

    testWidgets('cancelling asks first and says it is final', (tester) async {
      final f = await _start(
        tester,
        seed: (f, _, _) =>
            f.recurring.seed(name: 'Rent', amount: 80000, due: _day(6)),
      );
      await tester.tap(find.widgetWithText(ListTile, 'Rent').last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Cancel this schedule'));
      await tester.tap(find.text('Cancel this schedule'));
      await tester.pumpAndSettle();

      expect(find.textContaining('cannot be restarted'), findsOneWidget);
      await tester.tap(find.text('Keep it'));
      await tester.pumpAndSettle();
      expect(f.recurring.statusCalls, isEmpty);
      expect(f.recurring.statusOf('Rent'), RecurringStatus.active);

      await tester.tap(find.text('Cancel this schedule'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel schedule'));
      await tester.pumpAndSettle();
      expect(f.recurring.statusOf('Rent'), RecurringStatus.cancelled);
      expect(find.text('Cancelled'), findsOneWidget);
    });

    testWidgets(
      'a cancelled schedule is shown as history and cannot be edited',
      (tester) async {
        await _start(
          tester,
          seed: (f, _, _) => f.recurring.seed(
            name: 'Old gym',
            amount: 9000,
            due: _day(-40),
            status: RecurringStatus.cancelled,
          ),
        );
        await tester.tap(find.widgetWithText(ListTile, 'Old gym').last);
        await tester.pumpAndSettle();

        expect(
          find.textContaining('This schedule was cancelled'),
          findsOneWidget,
        );
        expect(find.widgetWithText(FilledButton, 'Save changes'), findsNothing);
        expect(find.text('Pause'), findsNothing);
      },
    );
  });

  group('while account deletion is pending (read-only)', () {
    testWidgets(
      'schedules can be read but not changed, and nothing can be recorded',
      (tester) async {
        final f = await _start(
          tester,
          profile: _onboarded(deletion: FakeProfileRepository.scheduledDate),
          seed: (f, _, _) =>
              f.recurring.seed(name: 'Rent', amount: 80000, due: _day(3)),
        );

        expect(find.text('Rent'), findsWidgets, reason: 'readable');
        expect(
          tester
              .widget<FloatingActionButton>(find.byType(FloatingActionButton))
              .onPressed,
          isNull,
        );

        await tester.tap(find.text('Rent').first);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Record payment'),
              )
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<OutlinedButton>(
                find.widgetWithText(OutlinedButton, 'Skip this one'),
              )
              .onPressed,
          isNull,
        );
        expect(f.recurring.paymentCalls, isEmpty);
      },
    );
  });
}
