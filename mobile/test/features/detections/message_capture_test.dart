import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/detections/domain/detected_transaction.dart';
import 'package:finpilot/features/profile/domain/profile_repository.dart';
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
