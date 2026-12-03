import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/goals/domain/savings_goal.dart';
import 'package:finpilot/features/profile/domain/profile_repository.dart';
import 'package:finpilot/shared/money/money.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fake_ledger.dart';
import '../../support/fakes.dart';
import '../../support/pump_app.dart';

const _user = AuthUser(id: 'user-1', email: 'aline@example.rw');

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

Future<LedgerFixture> _start(
  WidgetTester tester, {
  void Function(LedgerFixture f)? seed,
  FakeProfileRepository? profile,
  bool open = true,
}) async {
  final f = LedgerFixture();
  f.ledger.addAccount('Bank', opening: 500000);
  seed?.call(f);
  await pumpApp(
    tester,
    auth: FakeAuthRepository(initialUser: _user),
    profile: profile ?? _onboarded(),
    ledger: f,
  );
  if (open) {
    await openTab(tester, 'Plan');
    await tester.tap(find.text('Savings goals'));
    await tester.pumpAndSettle();
  }
  return f;
}

void main() {
  testWidgets('empty state explains that goals are plans', (tester) async {
    await _start(tester);
    expect(find.textContaining('No goals yet'), findsOneWidget);
    expect(find.textContaining('does not move money'), findsOneWidget);
  });

  testWidgets('a goal shows progress and the monthly amount needed', (
    tester,
  ) async {
    await _start(
      tester,
      seed: (f) => f.goals.seed(
        name: 'Phone',
        target: 300000,
        saved: 100000,
        targetDate: _day(90),
      ),
    );
    expect(find.text('Phone'), findsOneWidget);
    expect(find.text('33%'), findsOneWidget);
    expect(find.text('RWF 100,000 of RWF 300,000'), findsOneWidget);
    expect(find.textContaining('90 days left'), findsOneWidget);
    expect(find.textContaining('a month'), findsOneWidget);
  });

  testWidgets('the Plan tab summarises goals', (tester) async {
    await _start(
      tester,
      open: false,
      seed: (f) => f.goals.seed(name: 'Phone', target: 300000, saved: 100000),
    );
    await openTab(tester, 'Plan');
    expect(
      find.textContaining('RWF 100,000 set aside of RWF 300,000'),
      findsOneWidget,
    );
  });

  testWidgets('adding a goal creates it and shows it in the list', (
    tester,
  ) async {
    final f = await _start(tester);
    await tester.tap(find.text('Add goal'));
    await tester.pumpAndSettle();
    await tester.enterText(field('What are you saving for?'), 'School fees');
    await tester.enterText(field('Target amount (RWF)'), '250000');
    await tester.tap(find.widgetWithText(FilledButton, 'Add goal'));
    await tester.pumpAndSettle();
    expect(f.goals.createCalls, ['School fees']);
    expect(find.text('School fees'), findsOneWidget);
    expect(find.text('0%'), findsOneWidget);
  });

  testWidgets('a goal needs a name and a positive target', (tester) async {
    final f = await _start(tester);
    await tester.tap(find.text('Add goal'));
    await tester.pumpAndSettle();
    await tester.enterText(field('Target amount (RWF)'), '0');
    await tester.tap(find.widgetWithText(FilledButton, 'Add goal'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a name for the goal.'), findsOneWidget);
    expect(f.goals.createCalls, isEmpty);
  });

  testWidgets('setting money aside updates progress and history', (
    tester,
  ) async {
    final f = await _start(
      tester,
      seed: (f) => f.goals.seed(name: 'Phone', target: 300000),
    );
    await tester.tap(find.text('Phone'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Set money aside'));
    await tester.pumpAndSettle();
    await tester.enterText(field('Amount (RWF)'), '75000');
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(f.goals.contributionCalls, hasLength(1));
    expect(find.text('RWF 75,000 of RWF 300,000'), findsOneWidget);
    expect(find.text('+RWF 75,000'), findsOneWidget);
  });

  testWidgets('a failed save is retried with the same operation id', (
    tester,
  ) async {
    final f = await _start(
      tester,
      seed: (f) => f.goals.seed(name: 'Phone', target: 300000),
    );
    f.goals.failNextContribution = true;
    await tester.tap(find.text('Phone'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Set money aside'));
    await tester.pumpAndSettle();
    await tester.enterText(field('Amount (RWF)'), '50000');
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(find.text('No connection.'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    final calls = f.goals.contributionCalls;
    expect(calls, hasLength(2));
    expect(calls[0].operationId, calls[1].operationId);
    expect(find.text('RWF 50,000 of RWF 300,000'), findsOneWidget);
  });

  testWidgets('taking out more than is saved is refused', (tester) async {
    final f = await _start(
      tester,
      seed: (f) => f.goals.seed(name: 'Phone', target: 300000, saved: 40000),
    );
    await tester.tap(find.text('Phone'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Take money out'));
    await tester.pumpAndSettle();
    await tester.enterText(field('Amount (RWF)'), '90000');
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(find.textContaining('cannot take out more'), findsOneWidget);
    expect(f.goals.contributionCalls.single.kind, ContributionKind.withdrawal);
  });

  testWidgets('taking money out is unavailable when nothing is saved', (
    tester,
  ) async {
    await _start(
      tester,
      seed: (f) => f.goals.seed(name: 'Phone', target: 300000),
    );
    await tester.tap(find.text('Phone'));
    await tester.pumpAndSettle();
    final button = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Take money out'),
    );
    expect(button.onPressed, isNull);
  });

  testWidgets('a contribution can be based on a transfer', (tester) async {
    final f = await _start(
      tester,
      seed: (f) {
        f.goals.seed(name: 'Phone', target: 300000);
        f.goals.linkable.add(
          LinkableTransfer(
            transactionId: 'tx-1',
            accountName: 'Savings',
            date: _day(-2),
            amount: const Money(100000),
            available: const Money(100000),
          ),
        );
      },
    );
    await tester.tap(find.text('Phone'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Set money aside'));
    await tester.pumpAndSettle();
    await tester.enterText(field('Amount (RWF)'), '60000');
    await tester.tap(find.text('Not based on a transfer'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Savings').last);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(f.goals.contributionCalls.single.transactionId, 'tx-1');
  });

  testWidgets('archiving hides the actions and the goal can come back', (
    tester,
  ) async {
    final f = await _start(
      tester,
      seed: (f) => f.goals.seed(name: 'Phone', target: 300000),
    );
    await tester.tap(find.text('Phone'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Archive goal'));
    await tester.pumpAndSettle();
    expect(f.goals.archiveCalls.single.archived, isTrue);
    expect(find.text('Set money aside'), findsNothing);
    await tester.tap(find.text('Bring this goal back'));
    await tester.pumpAndSettle();
    expect(find.text('Set money aside'), findsOneWidget);
  });

  testWidgets('editing a goal saves the new target', (tester) async {
    final f = await _start(
      tester,
      seed: (f) => f.goals.seed(name: 'Phone', target: 300000),
    );
    await tester.tap(find.text('Phone'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit goal'));
    await tester.pumpAndSettle();
    await tester.enterText(field('Target amount (RWF)'), '400000');
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();
    expect(f.goals.updateCalls, ['Phone']);
    expect(find.text('RWF 0 of RWF 400,000'), findsOneWidget);
  });

  testWidgets('a reached goal says so', (tester) async {
    await _start(
      tester,
      seed: (f) => f.goals.seed(name: 'Phone', target: 100000, saved: 100000),
    );
    expect(find.text('Goal reached'), findsOneWidget);
    expect(find.text('100%'), findsOneWidget);
  });

  testWidgets('a passed date is shown as passed', (tester) async {
    await _start(
      tester,
      seed: (f) => f.goals.seed(
        name: 'Phone',
        target: 100000,
        saved: 10000,
        targetDate: _day(-5),
      ),
    );
    expect(find.textContaining('Target date passed'), findsOneWidget);
  });

  testWidgets('a failed load can be retried', (tester) async {
    final f = await _start(
      tester,
      seed: (f) {
        f.goals.seed(name: 'Phone', target: 300000);
        f.goals.failOverview = true;
      },
    );
    expect(find.text('Goals could not be loaded.'), findsOneWidget);
    f.goals.failOverview = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('Phone'), findsOneWidget);
  });

  testWidgets('goals are read-only during the deletion grace period', (
    tester,
  ) async {
    await _start(
      tester,
      profile: _onboarded(deletion: _day(20)),
      seed: (f) => f.goals.seed(name: 'Phone', target: 300000),
    );
    final fab = tester.widget<FloatingActionButton>(
      find.byType(FloatingActionButton),
    );
    expect(fab.onPressed, isNull);
    await tester.tap(find.text('Phone'));
    await tester.pumpAndSettle();
    final set = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Set money aside'),
    );
    expect(set.onPressed, isNull);
  });
}
