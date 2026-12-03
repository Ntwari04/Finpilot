import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/profile/domain/profile_repository.dart';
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

class _Started {
  _Started(this.f, this.bankId);

  final LedgerFixture f;
  final String bankId;
}

Future<_Started> _start(
  WidgetTester tester, {
  void Function(LedgerFixture f)? seed,
  FakeProfileRepository? profile,
  bool open = true,
}) async {
  final f = LedgerFixture();
  final bank = f.ledger.addAccount('Bank', opening: 500000);
  seed?.call(f);
  await pumpApp(
    tester,
    auth: FakeAuthRepository(initialUser: _user),
    profile: profile ?? _onboarded(),
    ledger: f,
  );
  if (open) {
    await openTab(tester, 'Plan');
    await tester.tap(find.text('Debts'));
    await tester.pumpAndSettle();
  }
  return _Started(f, bank);
}

Future<void> _openDebt(WidgetTester tester, String name) async {
  await tester.tap(find.text(name));
  await tester.pumpAndSettle();
}

Future<void> _openPayment(WidgetTester tester) async {
  await tester.tap(find.text('Record payment'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('empty state explains what a debt is for', (tester) async {
    await _start(tester);
    expect(find.textContaining('No debts yet'), findsOneWidget);
    expect(find.textContaining('ordinary expense'), findsOneWidget);
  });

  testWidgets('a debt shows what is owed, progress and the next due date', (
    tester,
  ) async {
    await _start(
      tester,
      seed: (f) => f.debts.seed(
        name: 'Bank loan',
        creditor: 'Equity Bank',
        balance: 500000,
        paid: 100000,
        minimum: 50000,
        dueDay: _day(10).day,
      ),
    );
    // 100,000 of a 500,000 starting balance has been paid off.
    expect(find.text('Bank loan'), findsOneWidget);
    expect(find.text('Equity Bank'), findsOneWidget);
    expect(find.text('20% paid'), findsOneWidget);
    expect(find.text('RWF 400,000 still owed of RWF 500,000'), findsOneWidget);
    expect(find.textContaining('Next payment'), findsOneWidget);
    expect(find.textContaining('Minimum RWF 50,000'), findsOneWidget);
    expect(find.text('Still owed: RWF 400,000'), findsOneWidget);
  });

  testWidgets('the Plan tab summarises what is owed', (tester) async {
    await _start(
      tester,
      open: false,
      seed: (f) {
        f.debts.seed(name: 'Loan', balance: 300000);
        f.debts.seed(name: 'Friend', balance: 20000);
      },
    );
    await openTab(tester, 'Plan');
    expect(
      find.textContaining('2 debts: RWF 320,000 still owed'),
      findsOneWidget,
    );
  });

  testWidgets('adding a debt creates it and shows it in the list', (
    tester,
  ) async {
    final s = await _start(tester);
    await tester.tap(find.text('Add debt'));
    await tester.pumpAndSettle();
    await tester.enterText(field('What is the debt?'), 'Phone on credit');
    await tester.enterText(field('Amount owed now (RWF)'), '120000');
    await tester.enterText(field('Minimum payment (RWF, optional)'), '15000');
    await tester.enterText(
      field('Day of the month it is due (optional)'),
      '28',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Add debt'));
    await tester.pumpAndSettle();
    expect(s.f.debts.createCalls, ['Phone on credit']);
    expect(find.text('Phone on credit'), findsOneWidget);
    expect(find.text('0% paid'), findsOneWidget);
  });

  testWidgets('a debt needs a name, a balance and a day from 1 to 31', (
    tester,
  ) async {
    final s = await _start(tester);
    await tester.tap(find.text('Add debt'));
    await tester.pumpAndSettle();
    await tester.enterText(field('Amount owed now (RWF)'), '0');
    await tester.enterText(
      field('Day of the month it is due (optional)'),
      '32',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Add debt'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a name for the debt.'), findsOneWidget);
    expect(find.text('Enter an amount greater than zero.'), findsOneWidget);
    expect(find.text('Enter a day from 1 to 31.'), findsOneWidget);
    expect(s.f.debts.createCalls, isEmpty);
  });

  testWidgets('a payment is split: only principal lowers what is owed', (
    tester,
  ) async {
    final s = await _start(
      tester,
      seed: (f) => f.debts.seed(name: 'Loan', balance: 300000),
    );
    await _openDebt(tester, 'Loan');
    await _openPayment(tester);
    await tester.enterText(field('Reduces the debt (RWF)'), '40000');
    await tester.enterText(field('Interest (RWF, optional)'), '8000');
    await tester.enterText(field('Fees (RWF, optional)'), '2000');
    await tester.pumpAndSettle();
    expect(find.text('Total paid: RWF 50,000'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    final call = s.f.debts.paymentCalls.single;
    expect((call.principal, call.interest, call.fee), (40000, 8000, 2000));
    // The whole 50,000 left the account; only 40,000 came off the debt.
    expect(s.f.ledger.balanceOf(s.bankId), 450000);
    expect(find.text('RWF 260,000 still owed of RWF 300,000'), findsOneWidget);
    expect(
      find.textContaining('RWF 8,000 in interest, RWF 2,000 in fees'),
      findsOneWidget,
    );
    expect(find.text('RWF 50,000'), findsOneWidget);
    expect(
      find.textContaining('RWF 40,000 off the debt, RWF 8,000 interest'),
      findsOneWidget,
    );
  });

  testWidgets('a payment is suggested at the minimum', (tester) async {
    await _start(
      tester,
      seed: (f) => f.debts.seed(name: 'Loan', balance: 300000, minimum: 25000),
    );
    await _openDebt(tester, 'Loan');
    await _openPayment(tester);
    final box = tester.widget<TextFormField>(field('Reduces the debt (RWF)'));
    expect(box.controller!.text, '25000');
  });

  testWidgets('paying more than is owed is refused before anything is sent', (
    tester,
  ) async {
    final s = await _start(
      tester,
      seed: (f) => f.debts.seed(name: 'Loan', balance: 30000),
    );
    await _openDebt(tester, 'Loan');
    await _openPayment(tester);
    await tester.enterText(field('Reduces the debt (RWF)'), '30001');
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(find.textContaining('more than the RWF 30,000'), findsOneWidget);
    expect(s.f.debts.paymentCalls, isEmpty);
  });

  testWidgets('a payment of nothing is refused', (tester) async {
    final s = await _start(
      tester,
      seed: (f) => f.debts.seed(name: 'Loan', balance: 30000),
    );
    await _openDebt(tester, 'Loan');
    await _openPayment(tester);
    await tester.enterText(field('Reduces the debt (RWF)'), '0');
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(find.text('Enter an amount greater than zero.'), findsOneWidget);
    expect(s.f.debts.paymentCalls, isEmpty);
  });

  testWidgets('interest alone can be recorded and leaves the debt as it was', (
    tester,
  ) async {
    final s = await _start(
      tester,
      seed: (f) => f.debts.seed(name: 'Loan', balance: 300000),
    );
    await _openDebt(tester, 'Loan');
    await _openPayment(tester);
    await tester.enterText(field('Reduces the debt (RWF)'), '0');
    await tester.enterText(field('Interest (RWF, optional)'), '5000');
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(s.f.ledger.balanceOf(s.bankId), 495000);
    expect(find.text('RWF 300,000 still owed of RWF 300,000'), findsOneWidget);
  });

  testWidgets('a failed save is retried with the same operation id', (
    tester,
  ) async {
    final s = await _start(
      tester,
      seed: (f) => f.debts.seed(name: 'Loan', balance: 300000),
    );
    s.f.debts.failNextPayment = true;
    await _openDebt(tester, 'Loan');
    await _openPayment(tester);
    await tester.enterText(field('Reduces the debt (RWF)'), '50000');
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(find.text('No connection.'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    final calls = s.f.debts.paymentCalls;
    expect(calls, hasLength(2));
    expect(calls[0].operationId, calls[1].operationId);
    expect(s.f.ledger.balanceOf(s.bankId), 450000);
  });

  testWidgets('a debt that is paid off says so', (tester) async {
    await _start(
      tester,
      seed: (f) => f.debts.seed(name: 'Friend', balance: 20000, paid: 0),
    );
    await _openDebt(tester, 'Friend');
    await _openPayment(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(find.text('Paid off'), findsOneWidget);
    expect(find.text('100% paid'), findsOneWidget);
  });

  testWidgets('archiving hides the actions and the debt can come back', (
    tester,
  ) async {
    final s = await _start(
      tester,
      seed: (f) => f.debts.seed(name: 'Loan', balance: 300000),
    );
    await _openDebt(tester, 'Loan');
    await tester.tap(find.text('Archive debt'));
    await tester.pumpAndSettle();
    expect(s.f.debts.archiveCalls.single.archived, isTrue);
    expect(find.text('Record payment'), findsNothing);
    await tester.tap(find.text('Bring this debt back'));
    await tester.pumpAndSettle();
    expect(find.text('Record payment'), findsOneWidget);
  });

  testWidgets('editing a debt saves the new balance and minimum', (
    tester,
  ) async {
    final s = await _start(
      tester,
      seed: (f) => f.debts.seed(name: 'Loan', balance: 300000),
    );
    await _openDebt(tester, 'Loan');
    await tester.tap(find.text('Edit debt'));
    await tester.pumpAndSettle();
    await tester.enterText(field('Starting balance (RWF)'), '350000');
    await tester.enterText(field('Minimum payment (RWF, optional)'), '20000');
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();
    expect(s.f.debts.updateCalls, ['Loan']);
    expect(find.text('RWF 350,000 still owed of RWF 350,000'), findsOneWidget);
    expect(find.textContaining('Minimum RWF 20,000'), findsOneWidget);
  });

  testWidgets('a failed load can be retried', (tester) async {
    final s = await _start(
      tester,
      seed: (f) {
        f.debts.seed(name: 'Loan', balance: 300000);
        f.debts.failOverview = true;
      },
    );
    expect(find.text('Debts could not be loaded.'), findsOneWidget);
    s.f.debts.failOverview = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('Loan'), findsOneWidget);
  });

  testWidgets('debts are read-only during the deletion grace period', (
    tester,
  ) async {
    await _start(
      tester,
      profile: _onboarded(deletion: _day(20)),
      seed: (f) => f.debts.seed(name: 'Loan', balance: 300000),
    );
    final fab = tester.widget<FloatingActionButton>(
      find.byType(FloatingActionButton),
    );
    expect(fab.onPressed, isNull);
    await _openDebt(tester, 'Loan');
    final pay = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Record payment'),
    );
    expect(pay.onPressed, isNull);
  });

  testWidgets('a payment the account cannot cover warns before saving', (
    tester,
  ) async {
    await _start(
      tester,
      seed: (f) => f.debts.seed(name: 'Loan', balance: 700000),
    );
    await _openDebt(tester, 'Loan');
    await _openPayment(tester);
    expect(find.text('Bank will be overdrawn by RWF 200,000.'), findsOneWidget);
  });

  testWidgets('a payment the account covers shows no warning', (tester) async {
    await _start(
      tester,
      seed: (f) => f.debts.seed(name: 'Loan', balance: 300000),
    );
    await _openDebt(tester, 'Loan');
    await _openPayment(tester);
    expect(find.textContaining('overdrawn'), findsNothing);
  });

  testWidgets('a validation message clears once the field is corrected', (
    tester,
  ) async {
    await _start(
      tester,
      seed: (f) => f.debts.seed(name: 'Loan', balance: 300000),
    );
    await _openDebt(tester, 'Loan');
    await _openPayment(tester);
    final field = find.widgetWithText(TextFormField, 'Reduces the debt (RWF)');
    await tester.enterText(field, 'abc');
    await tester.pumpAndSettle();
    expect(find.textContaining('Enter a whole amount'), findsOneWidget);
    await tester.enterText(field, '5000');
    await tester.pumpAndSettle();
    expect(find.textContaining('Enter a whole amount'), findsNothing);
  });
}
