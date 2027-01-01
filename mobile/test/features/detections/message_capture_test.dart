import 'package:finpilot/features/accounts/domain/account.dart';
import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/detections/domain/detected_transaction.dart';
import 'package:finpilot/features/profile/domain/profile_repository.dart';
import 'package:finpilot/shared/money/money.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fake_ledger.dart';
import '../../support/fakes.dart';
import '../../support/pump_app.dart';

Future<void> _open(WidgetTester tester, LedgerFixture fixture) async {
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
  await tester.tap(find.byTooltip('Settings'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Message capture'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a key is made, shown once and can be turned off', (
    tester,
  ) async {
    final fixture = LedgerFixture();
    await _open(tester, fixture);

    await tester.tap(find.text('Create a key'));
    await tester.pumpAndSettle();
    expect(find.text('fpm_test-key-1'), findsOneWidget);
    expect(find.text('Replace the key'), findsOneWidget);

    await tester.tap(find.text('Turn off capture'));
    await tester.pumpAndSettle();
    expect(find.text('fpm_test-key-1'), findsNothing);
    expect(find.text('Create a key'), findsOneWidget);
  });

  testWidgets('automatic adding asks for the account and can be undone', (
    tester,
  ) async {
    final fixture = LedgerFixture();
    await fixture.accounts.create(
      name: 'MTN MoMo',
      type: AccountType.mobileMoney,
      openingBalance: const Money(1000),
    );
    await _open(tester, fixture);
    await tester.tap(find.text('Create a key'));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('M-Money payments'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('M-Money payments'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('MTN MoMo'));
    await tester.pumpAndSettle();
    expect(find.text('Added to MTN MoMo'), findsOneWidget);
    expect(fixture.detections.key.autoAdd, contains(DetectionSource.mMoney));

    await tester.tap(find.text('M-Money payments'));
    await tester.pumpAndSettle();
    expect(fixture.detections.key.autoAdd, isEmpty);
  });

  testWidgets('an account says when a message reports a different balance', (
    tester,
  ) async {
    final fixture = LedgerFixture();
    final id = await fixture.accounts.create(
      name: 'MTN MoMo',
      type: AccountType.mobileMoney,
      openingBalance: const Money(8500),
    );
    fixture.detections.balances[id] = MessageBalance(
      reported: const Money(7000),
      calculated: const Money(8500),
      at: DateTime(2027, 1, 1, 9),
    );
    await _open(tester, fixture);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Accounts').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('MTN MoMo'));
    await tester.pumpAndSettle();

    expect(find.textContaining('says RWF 7,000'), findsOneWidget);
    expect(find.text('Check balance'), findsOneWidget);
  });

  testWidgets('says so when capture is switched off', (tester) async {
    final fixture = LedgerFixture()
      ..detections.key = const MessageKeyStatus(enabled: false);

    await _open(tester, fixture);

    expect(find.textContaining('switched off on the server'), findsOneWidget);
    expect(find.text('Create a key'), findsNothing);
  });

  test('a row from the database keeps its sender', () {
    final item = DetectedTransaction.fromJson({
      'id': 'x',
      'amount': 1500,
      'direction': 'out',
      'counterparty': 'Shop',
      'detected_at': '2026-12-02T10:00:00Z',
      'status': 'pending',
      'source': 'rnit',
    });

    expect(item.source, DetectionSource.rnit);
  });
}
