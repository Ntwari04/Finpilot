import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/bills/presentation/bills_screen.dart';
import 'package:finpilot/features/debts/presentation/debt_detail_screen.dart';
import 'package:finpilot/features/notifications/presentation/notifications_screen.dart';
import 'package:finpilot/features/profile/domain/profile_repository.dart';
import 'package:finpilot/features/push/domain/push.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fake_ledger.dart';
import '../../support/fakes.dart';
import '../../support/pump_app.dart';

const _reminder = '11111111-1111-4111-8111-111111111111';
const _entity = '22222222-2222-4222-8222-222222222222';

PushTap _tap(String type) =>
    PushTap(notificationId: _reminder, entityType: type, entityId: _entity);

Future<void> _pump(
  WidgetTester tester,
  LedgerFixture fixture, {
  bool signedIn = true,
}) => pumpApp(
  tester,
  auth: FakeAuthRepository(
    initialUser: signedIn
        ? const AuthUser(id: 'user-1', email: 'aline@example.test')
        : null,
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

void main() {
  for (final (type, screen) in [
    ('recurring_occurrence', BillsScreen),
    ('debt', DebtDetailScreen),
    ('something_new', NotificationsScreen),
  ]) {
    testWidgets('tapping a $type notification opens its screen', (
      tester,
    ) async {
      final fixture = LedgerFixture();
      await _pump(tester, fixture);

      fixture.pushService.tapped.add(_tap(type));
      await tester.pumpAndSettle();

      expect(find.byType(screen), findsOneWidget);
    });
  }

  testWidgets('a notification that starts the app opens its screen', (
    tester,
  ) async {
    final fixture = LedgerFixture()
      ..pushService.startedBy = _tap('recurring_occurrence');

    await _pump(tester, fixture);

    expect(find.byType(BillsScreen), findsOneWidget);
  });

  testWidgets('nothing opens when nobody is signed in', (tester) async {
    final fixture = LedgerFixture()
      ..pushService.startedBy = _tap('recurring_occurrence');

    await _pump(tester, fixture, signedIn: false);

    expect(find.byType(BillsScreen), findsNothing);
    expect(field('Email'), findsOneWidget);
  });

  test('only database ids are accepted from a message', () {
    final good = {
      'notification_id': _reminder,
      'entity_type': 'debt',
      'entity_id': _entity,
    };

    expect(PushTap.fromData(good)?.entityId, _entity);
    expect(PushTap.fromData({...good, 'entity_id': '../settings'}), isNull);
    expect(PushTap.fromData({...good, 'notification_id': 5}), isNull);
    expect(PushTap.fromData(const {}), isNull);
  });
}
