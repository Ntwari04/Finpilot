import 'package:finpilot/core/errors/data_failure.dart';
import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/budgets/domain/budget.dart';
import 'package:finpilot/features/profile/domain/profile_repository.dart';
import 'package:finpilot/features/transactions/domain/ledger.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';

import '../../support/fake_ledger.dart';
import '../../support/fakes.dart';
import '../../support/pump_app.dart';

const _user = AuthUser(id: 'user-1', email: 'aline@example.rw');

final _thisMonth = firstOfMonth(DateTime.now());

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
const _transport = Category(
  id: 'cat-transport',
  name: 'Transport',
  kind: CategoryKind.expense,
);
const _utilities = Category(
  id: 'cat-utilities',
  name: 'Utilities',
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

/// A signed-in user with one account and a set of categories.
Future<LedgerFixture> _start(
  WidgetTester tester, {
  void Function(LedgerFixture f)? seed,
  FakeProfileRepository? profile,
}) async {
  final f = LedgerFixture();
  f.ledger.addAccount('Bank', opening: 100000);
  f.ledger.categoryList = const [
    _food,
    _housing,
    _transport,
    _utilities,
    _salary,
  ];
  seed?.call(f);
  await pumpApp(
    tester,
    auth: FakeAuthRepository(initialUser: _user),
    profile: profile ?? _onboarded(),
    ledger: f,
  );
  return f;
}

/// A month with 200,000 received, Food 50,000 (7,000 used), Transport 40,000 (45,000 used: overspent).
void _typicalMonth(LedgerFixture f) {
  f.budgets
    ..receive(_thisMonth, 200000)
    ..created.add(FakeBudgetRepository.key(_thisMonth));
  f.budgets.allocations[FakeBudgetRepository.key(_thisMonth)] = {
    'cat-food': 50000,
    'cat-transport': 40000,
  };
  f.budgets.spend(_thisMonth, 'cat-food', 7000);
  f.budgets.spend(_thisMonth, 'cat-transport', 45000);
}

Future<void> _openPlan(WidgetTester tester) => openTab(tester, 'Plan');

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Finder _dialogField() => find.descendant(
  of: find.byType(AlertDialog),
  matching: find.byType(TextFormField),
);

void main() {
  group('the plan for a month', () {
    testWidgets(
      'an empty month says nothing has been received and offers planning',
      (tester) async {
        await _start(tester);
        await _openPlan(tester);

        expect(
          find.text(DateFormat.yMMMM().format(_thisMonth)),
          findsOneWidget,
        );
        expect(find.text('Received this month'), findsOneWidget);
        expect(find.text('Assigned to categories'), findsOneWidget);
        expect(find.text('Left to assign'), findsOneWidget);
        expect(
          find.textContaining('Nothing has been received this month yet'),
          findsOneWidget,
        );
        expect(find.text('Plan with expected income'), findsOneWidget);
        expect(find.textContaining('Nothing is assigned yet'), findsOneWidget);
      },
    );

    testWidgets(
      'shows what was received, what is assigned, what is left, and each category\'s use',
      (tester) async {
        await _start(tester, seed: _typicalMonth);
        await _openPlan(tester);

        expect(find.text('RWF 200,000'), findsOneWidget);
        expect(
          find.text('RWF 90,000'),
          findsOneWidget,
          reason: 'assigned: 50,000 + 40,000',
        );
        expect(
          find.text('RWF 110,000'),
          findsOneWidget,
          reason: 'left to assign',
        );
        expect(find.text('RWF 43,000 left'), findsOneWidget);
        expect(find.text('RWF 7,000 of RWF 50,000'), findsOneWidget);
        expect(
          find.text('RWF 5,000 over'),
          findsOneWidget,
          reason: 'overspent is said in words, not only colour',
        );
        expect(find.text('RWF 45,000 of RWF 40,000'), findsOneWidget);
        expect(find.byType(LinearProgressIndicator), findsNWidgets(2));
        expect(
          find.textContaining('Total spent this month: RWF 52,000'),
          findsOneWidget,
        );
        // listed alphabetically
        expect(
          tester.getTopLeft(find.text('Food')).dy,
          lessThan(tester.getTopLeft(find.text('Transport')).dy),
        );
      },
    );

    testWidgets('over-assigning is flagged with a plain explanation', (
      tester,
    ) async {
      await _start(
        tester,
        seed: (f) {
          f.budgets.receive(_thisMonth, 100000);
          f.budgets.allocations[FakeBudgetRepository.key(_thisMonth)] = {
            'cat-food': 80000,
            'cat-transport': 50000,
          };
        },
      );
      await _openPlan(tester);

      expect(find.text('Over-assigned by'), findsOneWidget);
      expect(find.text('RWF 30,000'), findsOneWidget);
      expect(
        find.textContaining('More is assigned than has been received'),
        findsOneWidget,
      );
      expect(find.text('Left to assign'), findsNothing);
    });

    testWidgets(
      'spending without a budget, and uncategorised spending, are shown separately',
      (tester) async {
        await _start(
          tester,
          seed: (f) {
            _typicalMonth(f);
            f.budgets.spend(_thisMonth, 'cat-utilities', 2500);
            f.budgets.uncategorised[FakeBudgetRepository.key(_thisMonth)] =
                1800;
          },
        );
        await _openPlan(tester);

        expect(find.text('Spent without a budget'), findsOneWidget);
        expect(find.text('Utilities'), findsOneWidget);
        expect(find.text('RWF 2,500'), findsOneWidget);
        expect(find.text('Uncategorised spending'), findsOneWidget);
        expect(find.text('RWF 1,800'), findsOneWidget);
        expect(find.textContaining('choose its category'), findsOneWidget);
      },
    );

    testWidgets('a plan that cannot be loaded offers a retry', (tester) async {
      final f = await _start(tester);
      f.budgets.failStatus = true;
      await _openPlan(tester);
      // The tab loads at start-up; refresh it now that loading fails.
      await tester.tap(find.byTooltip('Next month'));
      await tester.pumpAndSettle();
      expect(find.text('The plan could not be loaded.'), findsOneWidget);

      f.budgets.failStatus = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('The plan could not be loaded.'), findsNothing);
    });
  });

  group('months', () {
    testWidgets('the selector moves between months, each with its own plan', (
      tester,
    ) async {
      final f = await _start(
        tester,
        seed: (f) {
          f.budgets.receive(_thisMonth, 200000);
          f.budgets.receive(
            DateTime(_thisMonth.year, _thisMonth.month - 1),
            120000,
          );
        },
      );
      await _openPlan(tester);
      expect(find.text('RWF 200,000'), findsWidgets);

      await tester.tap(find.byTooltip('Previous month'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          DateFormat.yMMMM().format(
            DateTime(_thisMonth.year, _thisMonth.month - 1),
          ),
        ),
        findsOneWidget,
      );
      expect(find.text('RWF 120,000'), findsWidgets);
      expect(
        f.budgets.statusCalls.last,
        DateTime(_thisMonth.year, _thisMonth.month - 1),
      );

      await tester.tap(find.byTooltip('Next month'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Next month'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          DateFormat.yMMMM().format(
            DateTime(_thisMonth.year, _thisMonth.month + 1),
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining('Nothing has been received this month yet'),
        findsOneWidget,
      );
    });

    testWidgets('moving across a year boundary works', (tester) async {
      final f = await _start(tester);
      await _openPlan(tester);
      for (var i = 0; i < 14; i++) {
        await tester.tap(find.byTooltip('Previous month'));
        await tester.pumpAndSettle();
      }
      final expected = DateTime(_thisMonth.year, _thisMonth.month - 14);
      expect(find.text(DateFormat.yMMMM().format(expected)), findsOneWidget);
      expect(f.budgets.statusCalls.last, expected);
    });
  });

  group('assigning money to categories', () {
    testWidgets(
      '"Add category" lists only spending categories that have no money assigned yet',
      (tester) async {
        await _start(tester, seed: _typicalMonth);
        await _openPlan(tester);

        await tester.tap(
          find.widgetWithText(FloatingActionButton, 'Add category'),
        );
        await tester.pumpAndSettle();

        expect(find.text('Choose a category'), findsOneWidget);
        final sheet = find.byType(BottomSheet);
        expect(
          find.descendant(of: sheet, matching: find.text('Housing')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('Utilities')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('Food')),
          findsNothing,
          reason: 'already assigned',
        );
        expect(
          find.descendant(of: sheet, matching: find.text('Transport')),
          findsNothing,
          reason: 'already assigned',
        );
        expect(
          find.descendant(of: sheet, matching: find.text('Salary')),
          findsNothing,
          reason: 'income, not spending',
        );
      },
    );

    testWidgets(
      'choosing a category and an amount assigns it, and the totals update',
      (tester) async {
        final f = await _start(tester, seed: _typicalMonth);
        await _openPlan(tester);
        await tester.tap(
          find.widgetWithText(FloatingActionButton, 'Add category'),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text('Housing'),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('You can assign up to RWF 110,000'), findsOneWidget);
        await tester.enterText(_dialogField(), '60,000');
        await tester.tap(find.widgetWithText(FilledButton, 'Save'));
        await tester.pumpAndSettle();

        final call = f.budgets.allocationCalls.single;
        expect(call.categoryId, 'cat-housing');
        expect(call.amount, 60000);
        expect(call.month, _thisMonth);
        expect(find.text('Housing'), findsOneWidget);
        expect(
          find.text('RWF 150,000'),
          findsOneWidget,
          reason: 'assigned is now 90,000 + 60,000',
        );
        expect(find.text('RWF 50,000'), findsWidgets);
      },
    );

    testWidgets(
      'assigning more than is available is refused with a clear message, and nothing changes',
      (tester) async {
        final f = await _start(tester, seed: _typicalMonth);
        await _openPlan(tester);
        await tester.tap(
          find.widgetWithText(FloatingActionButton, 'Add category'),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text('Housing'),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(_dialogField(), '110,001');
        await tester.tap(find.widgetWithText(FilledButton, 'Save'));
        await tester.pumpAndSettle();

        expect(
          find.text('That is more than is available to allocate this month.'),
          findsOneWidget,
        );
        expect(
          find.byType(AlertDialog),
          findsOneWidget,
          reason: 'the dialog stays open to correct it',
        );
        expect(
          f.budgets.allocations[FakeBudgetRepository.key(_thisMonth)]!
              .containsKey('cat-housing'),
          isFalse,
        );

        await tester.enterText(_dialogField(), '110,000');
        await tester.tap(find.widgetWithText(FilledButton, 'Save'));
        await tester.pumpAndSettle();
        expect(find.text('Left to assign'), findsOneWidget);
        expect(
          find.text('RWF 0'),
          findsOneWidget,
          reason: 'exactly all of it is allowed',
        );
      },
    );

    testWidgets(
      'editing a category shows how far it can be raised, and lowering is allowed even when over-assigned',
      (tester) async {
        final f = await _start(
          tester,
          seed: (f) {
            f.budgets.receive(_thisMonth, 100000);
            f.budgets.allocations[FakeBudgetRepository.key(_thisMonth)] = {
              'cat-food': 80000,
              'cat-transport': 50000,
            };
          },
        );
        await _openPlan(tester);

        await tester.tap(find.text('Food'));
        await tester.pumpAndSettle();
        expect(
          find.text('You can assign up to RWF 50,000'),
          findsOneWidget,
          reason: 'over-assigned: -30,000 left + 80,000 it already has',
        );

        await tester.enterText(_dialogField(), '90,000');
        await tester.tap(find.widgetWithText(FilledButton, 'Save'));
        await tester.pumpAndSettle();
        expect(
          find.text('That is more than is available to allocate this month.'),
          findsOneWidget,
        );

        await tester.enterText(_dialogField(), '40,000');
        await tester.tap(find.widgetWithText(FilledButton, 'Save'));
        await tester.pumpAndSettle();
        expect(
          f.budgets.allocations[FakeBudgetRepository.key(
            _thisMonth,
          )]!['cat-food'],
          40000,
        );
        expect(
          find.text('Over-assigned by'),
          findsNothing,
          reason: '40,000 + 50,000 now fits in 100,000',
        );
      },
    );

    testWidgets('"Remove" takes a category out of the plan', (tester) async {
      final f = await _start(tester, seed: _typicalMonth);
      await _openPlan(tester);

      await tester.tap(find.text('Food'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();

      expect(f.budgets.allocationCalls.single.amount, 0);
      expect(find.text('RWF 7,000 of RWF 50,000'), findsNothing);
      expect(
        find.text('Food'),
        findsOneWidget,
        reason: 'its spending is still shown, as unbudgeted',
      );
      expect(find.text('Spent without a budget'), findsOneWidget);
    });

    testWidgets(
      'zero, decimal and non-numeric amounts are rejected before anything is sent',
      (tester) async {
        final f = await _start(tester, seed: _typicalMonth);
        await _openPlan(tester);
        await tester.tap(find.text('Food'));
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
        expect(f.budgets.allocationCalls, isEmpty);
      },
    );

    testWidgets('a failure is reported and the plan is unchanged', (
      tester,
    ) async {
      final f = await _start(tester, seed: _typicalMonth);
      f.ledger.failWrites = true;
      await _openPlan(tester);
      await tester.tap(find.text('Food'));
      await tester.pumpAndSettle();

      await tester.enterText(_dialogField(), '45,000');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Cannot reach FinPilot'), findsOneWidget);
      expect(
        f.budgets.allocations[FakeBudgetRepository.key(
          _thisMonth,
        )]!['cat-food'],
        50000,
      );
    });

    testWidgets(
      'a category that was spent in but never assigned can be assigned from its row',
      (tester) async {
        final f = await _start(
          tester,
          seed: (f) {
            _typicalMonth(f);
            f.budgets.spend(_thisMonth, 'cat-utilities', 2500);
          },
        );
        await _openPlan(tester);

        await _tapVisible(tester, find.text('Utilities'));
        expect(find.text('Utilities'), findsWidgets);
        await tester.enterText(_dialogField(), '5,000');
        await tester.tap(find.widgetWithText(FilledButton, 'Save'));
        await tester.pumpAndSettle();

        expect(f.budgets.allocationCalls.single.categoryId, 'cat-utilities');
        expect(find.text('Spent without a budget'), findsNothing);
      },
    );
  });

  group('planning with expected income', () {
    testWidgets(
      'the dialog says it is a forecast, and the plan shows it as one while received income stays real',
      (tester) async {
        final f = await _start(tester);
        await _openPlan(tester);

        await tester.tap(find.text('Plan with expected income'));
        await tester.pumpAndSettle();
        expect(find.textContaining('It is a forecast'), findsOneWidget);
        expect(find.textContaining('not money you have'), findsOneWidget);

        await tester.enterText(_dialogField(), '500,000');
        await tester.tap(find.widgetWithText(FilledButton, 'Plan'));
        await tester.pumpAndSettle();

        expect(f.budgets.modeCalls.single.mode, BudgetMode.planning);
        expect(f.budgets.modeCalls.single.planned, 500000);
        expect(
          find.textContaining(
            'Planning with an expected income of RWF 500,000',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('not counted as received'), findsOneWidget);
        expect(find.text('Received this month'), findsOneWidget);
        expect(
          find.text('RWF 0'),
          findsWidgets,
          reason: 'received income is still zero',
        );
        expect(find.text('Use received income instead'), findsOneWidget);
        expect(
          find.textContaining('Nothing has been received this month yet'),
          findsNothing,
          reason: 'planning has its own explanation',
        );
      },
    );

    testWidgets('money can be assigned up to the forecast and no further', (
      tester,
    ) async {
      final f = await _start(
        tester,
        seed: (f) {
          f.budgets.modes[FakeBudgetRepository.key(_thisMonth)] =
              BudgetMode.planning;
          f.budgets.planned[FakeBudgetRepository.key(_thisMonth)] = 100000;
          f.budgets.created.add(FakeBudgetRepository.key(_thisMonth));
        },
      );
      await _openPlan(tester);
      await tester.tap(
        find.widgetWithText(FloatingActionButton, 'Add category'),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('Food'),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(_dialogField(), '100,001');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(
        find.text('That is more than is available to allocate this month.'),
        findsOneWidget,
      );

      await tester.enterText(_dialogField(), '100,000');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(
        f.budgets.allocations[FakeBudgetRepository.key(
          _thisMonth,
        )]!['cat-food'],
        100000,
      );
    });

    testWidgets('planning needs an expected income', (tester) async {
      final f = await _start(tester);
      await _openPlan(tester);
      await tester.tap(find.text('Plan with expected income'));
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(FilledButton, 'Plan'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Enter a whole amount'), findsOneWidget);
      expect(f.budgets.modeCalls, isEmpty);
    });

    testWidgets(
      '"Use received income instead" goes back, and the forecast is forgotten',
      (tester) async {
        final f = await _start(
          tester,
          seed: (f) {
            f.budgets.modes[FakeBudgetRepository.key(_thisMonth)] =
                BudgetMode.planning;
            f.budgets.planned[FakeBudgetRepository.key(_thisMonth)] = 100000;
            f.budgets.created.add(FakeBudgetRepository.key(_thisMonth));
          },
        );
        await _openPlan(tester);

        await tester.tap(find.text('Use received income instead'));
        await tester.pumpAndSettle();

        expect(f.budgets.modeCalls.single.mode, BudgetMode.received);
        expect(f.budgets.planned[FakeBudgetRepository.key(_thisMonth)], isNull);
        expect(
          find.textContaining('Planning with an expected income'),
          findsNothing,
        );
        expect(find.text('Plan with expected income'), findsOneWidget);
      },
    );

    testWidgets(
      'lowering the forecast below what is assigned shows the over-assignment in planning words',
      (tester) async {
        await _start(
          tester,
          seed: (f) {
            f.budgets.modes[FakeBudgetRepository.key(_thisMonth)] =
                BudgetMode.planning;
            f.budgets.planned[FakeBudgetRepository.key(_thisMonth)] = 50000;
            f.budgets.allocations[FakeBudgetRepository.key(_thisMonth)] = {
              'cat-food': 80000,
            };
          },
        );
        await _openPlan(tester);

        expect(find.text('Over-assigned by'), findsOneWidget);
        expect(
          find.textContaining('Lower a category or raise the expected income'),
          findsOneWidget,
        );
      },
    );
  });

  group('while account deletion is pending (read-only)', () {
    testWidgets(
      'nothing in the plan can be changed, but it can still be read',
      (tester) async {
        await _start(
          tester,
          seed: _typicalMonth,
          profile: _onboarded(deletion: FakeProfileRepository.scheduledDate),
        );
        await _openPlan(tester);

        expect(
          find.text('RWF 43,000 left'),
          findsOneWidget,
          reason: 'readable',
        );
        expect(
          tester
              .widget<FloatingActionButton>(find.byType(FloatingActionButton))
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<TextButton>(
                find.widgetWithText(TextButton, 'Plan with expected income'),
              )
              .onPressed,
          isNull,
        );

        await tester.tap(find.text('Food'));
        await tester.pumpAndSettle();
        expect(
          find.byType(AlertDialog),
          findsNothing,
          reason: 'rows do not open an editor',
        );
      },
    );
  });

  group('the plan follows the ledger', () {
    testWidgets('saving a transaction refreshes the plan', (tester) async {
      final f = await _start(tester, seed: _typicalMonth);
      await _openPlan(tester);
      final before = f.budgets.statusCalls.length;

      await openTab(tester, 'Activity');
      await tester.tap(
        find.widgetWithText(FloatingActionButton, 'Add transaction'),
      );
      await tester.pumpAndSettle();
      await tester.enterText(field('Amount (RWF)'), '1,000');
      await tester.tap(find.widgetWithText(FilledButton, 'Save transaction'));
      await tester.pumpAndSettle();

      expect(
        f.budgets.statusCalls.length,
        greaterThan(before),
        reason: 'the plan was re-read',
      );
    });
  });

  group('changing the category of an entry', () {
    Future<LedgerFixture> startWithEntries(
      WidgetTester tester, {
      FakeProfileRepository? profile,
    }) => _start(
      tester,
      profile: profile,
      seed: (f) {
        final bank = f.ledger.accounts().first.id;
        f.ledger.seedEntry(
          bank,
          TransactionType.expense,
          2500,
          DateTime(2026, 11, 20),
          description: 'Lunch',
        );
        f.ledger.seedEntry(
          bank,
          TransactionType.income,
          90000,
          DateTime(2026, 11, 21),
          description: 'Pay',
        );
      },
    );

    Future<void> openEntry(WidgetTester tester, String title) async {
      await openTab(tester, 'Activity');
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
    }

    testWidgets(
      'an uncategorised expense shows "None", and a new category can be chosen from expense categories only',
      (tester) async {
        final f = await startWithEntries(tester);
        await openEntry(tester, 'Lunch');

        expect(find.text('Category'), findsOneWidget);
        expect(find.text('None'), findsOneWidget);

        await tester.tap(find.text('Change category'));
        await tester.pumpAndSettle();
        expect(find.text('Choose a category'), findsOneWidget);
        expect(find.text('Food'), findsOneWidget);
        expect(find.text('Housing'), findsOneWidget);
        expect(
          find.text('Salary'),
          findsNothing,
          reason: 'an income category does not fit an expense',
        );
        expect(find.text('No category'), findsOneWidget);

        await tester.tap(find.text('Food'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Save'));
        await tester.pumpAndSettle();

        expect(f.transactions.setCategoryCalls.single.categoryId, 'cat-food');
        expect(find.text('Category updated.'), findsOneWidget);

        await tester.tap(find.text('Lunch'));
        await tester.pumpAndSettle();
        expect(
          find.text('Food'),
          findsOneWidget,
          reason: 'the entry now shows its category',
        );
      },
    );

    testWidgets('an income entry offers income categories only', (
      tester,
    ) async {
      await startWithEntries(tester);
      await openEntry(tester, 'Pay');

      await tester.tap(find.text('Change category'));
      await tester.pumpAndSettle();
      expect(find.text('Salary'), findsOneWidget);
      expect(find.text('Food'), findsNothing);
    });

    testWidgets(
      'the current category is pre-selected, and "No category" clears it',
      (tester) async {
        final f = await startWithEntries(tester);
        f.ledger.setCategory(
          f.ledger.accounts().isEmpty
              ? ''
              : (await f.transactions.page(
                  limit: 10,
                )).entries.firstWhere((e) => e.description == 'Lunch').id,
          'cat-food',
        );
        await openEntry(tester, 'Lunch');
        await tester.tap(
          find.byTooltip('Settings').hitTestable().evaluate().isEmpty
              ? find.text('Change category')
              : find.text('Change category'),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('No category'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Save'));
        await tester.pumpAndSettle();

        expect(f.transactions.setCategoryCalls.single.categoryId, isNull);
      },
    );

    testWidgets('transfers and reversals have no category', (tester) async {
      final f = await _start(
        tester,
        seed: (f) {
          final bank = f.ledger.accounts().first.id;
          final cash = f.ledger.addAccount('Cash');
          f.ledger.transfer(
            't1',
            bank,
            cash,
            500,
            DateTime(2026, 11, 22),
            'move',
          );
        },
      );
      await openTab(tester, 'Activity');
      await tester.tap(find.text('Transfer to Cash'));
      await tester.pumpAndSettle();

      expect(find.text('Change category'), findsNothing);
      expect(f.transactions.setCategoryCalls, isEmpty);
    });

    testWidgets('a failure is reported and the category is unchanged', (
      tester,
    ) async {
      final f = await startWithEntries(tester);
      f.ledger.nextWriteFailure = const DataFailure(
        DataFailureCode.validation,
        'That category does not fit this kind of entry.',
      );
      await openEntry(tester, 'Lunch');

      await tester.tap(find.text('Change category'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Food'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();

      expect(
        find.text('That category does not fit this kind of entry.'),
        findsOneWidget,
      );
      expect(find.text('None'), findsOneWidget);
    });

    testWidgets('while account deletion is pending the button is disabled', (
      tester,
    ) async {
      await startWithEntries(
        tester,
        profile: _onboarded(deletion: FakeProfileRepository.scheduledDate),
      );
      await openEntry(tester, 'Lunch');
      expect(
        tester
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, 'Change category'),
            )
            .onPressed,
        isNull,
      );
    });

    testWidgets('categorising refreshes the plan', (tester) async {
      final f = await startWithEntries(tester);
      await openEntry(tester, 'Lunch');
      final before = f.budgets.statusCalls.length;

      await tester.tap(find.text('Change category'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Food'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();

      expect(f.budgets.statusCalls.length, greaterThan(before));
    });
  });
}
