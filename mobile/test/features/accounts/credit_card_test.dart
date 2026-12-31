import 'package:finpilot/features/accounts/domain/account.dart';
import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/profile/domain/profile_repository.dart';
import 'package:finpilot/shared/money/money.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fake_ledger.dart';
import '../../support/fakes.dart';
import '../../support/pump_app.dart';

Future<void> _openAccounts(WidgetTester tester, LedgerFixture fixture) async {
  await pumpApp(
    tester,
    auth: FakeAuthRepository(
      initialUser: const AuthUser(id: 'user-1', email: 'aline@example.test'),
    ),
    profile: FakeProfileRepository(
      profile: const Profile(
        id: 'user-1',
        fullName: 'Aline Uwase',
        onboardingCompleted: true,
      ),
    ),
    ledger: fixture,
  );
  await tester.tap(find.text('Accounts').last);
  await tester.pumpAndSettle();
}

Future<void> _field(WidgetTester tester, String label, String text) async {
  final field = find.widgetWithText(TextFormField, label);
  await tester.ensureVisible(field);
  await tester.enterText(field, text);
}

void main() {
  testWidgets('a card shows what is owed and the credit left', (tester) async {
    final fixture = LedgerFixture();
    await fixture.accounts.create(
      name: 'Visa',
      type: AccountType.creditCard,
      openingBalance: const Money(-20000),
      creditLimit: const Money(100000),
      dueDay: 15,
    );
    await _openAccounts(tester, fixture);

    expect(find.text('Owe RWF 20,000'), findsOneWidget);
    expect(find.text('Overdrawn'), findsNothing);

    await tester.tap(find.text('Visa'));
    await tester.pumpAndSettle();
    expect(find.text('You owe'), findsOneWidget);
    expect(find.text('Available RWF 80,000 of RWF 100,000'), findsOneWidget);
    expect(find.text('Payment due on day 15 of each month'), findsOneWidget);
  });

  testWidgets('an account can be edited without changing its balance', (
    tester,
  ) async {
    final fixture = LedgerFixture();
    final id = await fixture.accounts.create(
      name: 'Card',
      type: AccountType.other,
      openingBalance: const Money(5000),
    );
    await _openAccounts(tester, fixture);
    await tester.tap(find.text('Card'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Account options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit account'));
    await tester.pumpAndSettle();

    expect(find.textContaining('does not change the balance'), findsOneWidget);
    await _field(tester, 'Account name', 'My Visa');
    await tester.tap(find.byType(DropdownButtonFormField<AccountType>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Credit card').last);
    await tester.pumpAndSettle();
    await _field(tester, 'Credit limit (optional)', '300,000');
    await _field(tester, 'Payment day of month (optional)', '40');
    await tester.pumpAndSettle();
    expect(find.textContaining('day from 1 to 31'), findsOneWidget);
    await _field(tester, 'Payment day of month (optional)', '5');
    await tester.ensureVisible(find.text('Save changes'));
    await tester.tap(find.text('Save changes'));
    await tester.pumpAndSettle();

    final saved = (await fixture.accounts.list()).singleWhere(
      (a) => a.id == id,
    );
    expect(saved.name, 'My Visa');
    expect(saved.type, AccountType.creditCard);
    expect(saved.creditLimit, const Money(300000));
    expect(saved.dueDay, 5);
    expect(saved.balance, const Money(5000));
  });

  testWidgets('what you owe on a new card is stored below zero', (
    tester,
  ) async {
    final fixture = LedgerFixture();
    await _openAccounts(tester, fixture);
    await tester.tap(find.textContaining('Add account').first);
    await tester.pumpAndSettle();
    await _field(tester, 'Account name', 'Visa');
    await tester.tap(find.byType(DropdownButtonFormField<AccountType>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Credit card').last);
    await tester.pumpAndSettle();
    await _field(tester, 'Amount you owe today (RWF)', '45000');
    await tester.ensureVisible(find.text('Save account'));
    await tester.tap(find.text('Save account'));
    await tester.pumpAndSettle();

    expect(fixture.accounts.createCalls.single.opening, -45000);
  });
}
