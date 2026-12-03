import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/profile/domain/profile_repository.dart';
import 'package:finpilot/features/push/domain/push.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fake_ledger.dart';
import '../../support/fakes.dart';
import '../../support/pump_app.dart';

const _user = AuthUser(id: 'user-1', email: 'aline@example.rw');
const _token = 'device-token-aaaaaaaaaaaaaaaaaaaa';

FakeProfileRepository _onboarded({DateTime? deletion}) => FakeProfileRepository(
  profile: Profile(
    id: 'user-1',
    fullName: 'Aline Uwase',
    onboardingCompleted: true,
    deletionScheduledFor: deletion,
  ),
);

final _switch = find.widgetWithText(
  SwitchListTile,
  'Push messages on this phone',
);

Future<LedgerFixture> _start(
  WidgetTester tester, {
  bool available = true,
  bool storedChoice = false,
  void Function(LedgerFixture f)? seed,
  FakeProfileRepository? profile,
  bool openSettings = true,
}) async {
  final f = LedgerFixture();
  f.ledger.addAccount('Bank', opening: 500000);
  f.pushService.available = available;
  f.pushStore.value = storedChoice;
  seed?.call(f);
  await pumpApp(
    tester,
    auth: FakeAuthRepository(initialUser: _user),
    profile: profile ?? _onboarded(),
    ledger: f,
  );
  if (openSettings) {
    await tester.tap(find.byTooltip(RegExp(r'^Reminders')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Reminder settings'));
    await tester.pumpAndSettle();
  }
  return f;
}

bool _isOn(WidgetTester tester) => tester.widget<SwitchListTile>(_switch).value;

void main() {
  testWidgets('without a push provider the screen says push is not set up', (
    tester,
  ) async {
    await _start(tester, available: false);
    expect(find.text('Push messages are not set up yet'), findsOneWidget);
    expect(_switch, findsNothing);
  });

  testWidgets('turning push on asks permission and registers this phone', (
    tester,
  ) async {
    final f = await _start(tester);
    expect(_isOn(tester), isFalse);
    await tester.tap(_switch);
    await tester.pumpAndSettle();
    expect(f.pushService.permissionRequests, 1);
    expect(f.pushRepository.registered, [_token]);
    expect(f.pushStore.value, isTrue);
    expect(_isOn(tester), isTrue);
  });

  testWidgets('the screen promises no amounts or names in messages', (
    tester,
  ) async {
    await _start(tester);
    expect(find.textContaining('never shows amounts or names'), findsOneWidget);
  });

  testWidgets('a refused permission is explained and nothing is registered', (
    tester,
  ) async {
    final f = await _start(
      tester,
      seed: (f) => f.pushService.permission = PushPermission.denied,
    );
    await tester.tap(_switch);
    await tester.pumpAndSettle();
    expect(find.textContaining('blocked for FinPilot'), findsOneWidget);
    expect(f.pushRepository.registered, isEmpty);
    expect(f.pushStore.value, isFalse);
    expect(_isOn(tester), isFalse);
  });

  testWidgets('no device token: say so, register nothing', (tester) async {
    final f = await _start(tester, seed: (f) => f.pushService.token = null);
    await tester.tap(_switch);
    await tester.pumpAndSettle();
    expect(find.textContaining('could not be set up'), findsOneWidget);
    expect(f.pushRepository.registered, isEmpty);
    expect(_isOn(tester), isFalse);
  });

  testWidgets('if FinPilot cannot be reached the switch stays off', (
    tester,
  ) async {
    final f = await _start(
      tester,
      seed: (f) => f.pushRepository.failRegister = true,
    );
    await tester.tap(_switch);
    await tester.pumpAndSettle();
    expect(find.textContaining('Cannot reach FinPilot'), findsOneWidget);
    expect(f.pushStore.value, isFalse);
    expect(_isOn(tester), isFalse);
  });

  testWidgets(
    'a saved choice shows the switch on; turning it off unregisters',
    (tester) async {
      final f = await _start(tester, storedChoice: true);
      expect(_isOn(tester), isTrue);
      await tester.tap(_switch);
      await tester.pumpAndSettle();
      expect(f.pushRepository.unregistered, [_token]);
      expect(f.pushService.forgotten, isTrue);
      expect(f.pushStore.value, isFalse);
      expect(_isOn(tester), isFalse);
    },
  );

  testWidgets('if turning off cannot reach FinPilot it stays on and says so', (
    tester,
  ) async {
    final f = await _start(
      tester,
      storedChoice: true,
      seed: (f) => f.pushRepository.failUnregister = true,
    );
    await tester.tap(_switch);
    await tester.pumpAndSettle();
    expect(find.textContaining('Cannot reach FinPilot'), findsOneWidget);
    expect(_isOn(tester), isTrue);
    expect(f.pushStore.value, isTrue);
  });

  testWidgets('signing in with push on registers the phone for that person', (
    tester,
  ) async {
    final f = await _start(tester, storedChoice: true, openSettings: false);
    expect(f.pushRepository.registered, [_token]);
  });

  testWidgets('signing in with push off registers nothing', (tester) async {
    final f = await _start(tester, openSettings: false);
    expect(f.pushRepository.registered, isEmpty);
  });

  testWidgets('a rotated token is registered', (tester) async {
    final f = await _start(tester, storedChoice: true, openSettings: false);
    f.pushService.refreshes.add('rotated-token-bbbbbbbbbbbbbbbbbbbb');
    await tester.pumpAndSettle();
    expect(f.pushRepository.registered, [
      _token,
      'rotated-token-bbbbbbbbbbbbbbbbbbbb',
    ]);
  });

  testWidgets('signing out releases this phone and turns push off', (
    tester,
  ) async {
    final f = await _start(tester, storedChoice: true, openSettings: false);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();
    expect(f.pushRepository.unregistered, [_token]);
    expect(f.pushService.forgotten, isTrue);
    expect(f.pushStore.value, isFalse);
  });

  testWidgets('signing out still works when FinPilot cannot be reached', (
    tester,
  ) async {
    final f = await _start(
      tester,
      storedChoice: true,
      openSettings: false,
      seed: (f) => f.pushRepository.failUnregister = true,
    );
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();
    expect(find.text('Sign in'), findsWidgets);
    expect(f.pushStore.value, isFalse);
  });

  testWidgets('during the deletion grace period the switch is locked', (
    tester,
  ) async {
    final now = DateTime.now();
    await _start(
      tester,
      profile: _onboarded(
        deletion: DateTime(now.year, now.month, now.day + 20),
      ),
    );
    expect(tester.widget<SwitchListTile>(_switch).onChanged, isNull);
  });
}
