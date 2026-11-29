import 'package:flutter/material.dart' show AlertDialog;
import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/profile/domain/profile_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fakes.dart';
import '../../support/pump_app.dart';

const _signedIn = AuthUser(id: 'user-1', email: 'aline@example.rw');

FakeProfileRepository _onboarded({DateTime? deletion}) => FakeProfileRepository(
  profile: Profile(
    id: 'user-1',
    fullName: 'Aline Uwase',
    onboardingCompleted: true,
    deletionScheduledFor: deletion,
  ),
);

Future<void> _openSettings(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Settings'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('settings shows the name and email', (tester) async {
    await pumpApp(
      tester,
      auth: FakeAuthRepository(initialUser: _signedIn),
      profile: _onboarded(),
    );
    await _openSettings(tester);

    expect(find.text('Aline Uwase'), findsOneWidget);
    expect(find.text('aline@example.rw'), findsOneWidget);
  });

  testWidgets('sign out ends the session and returns to sign in', (
    tester,
  ) async {
    final auth = FakeAuthRepository(initialUser: _signedIn);
    await pumpApp(tester, auth: auth, profile: _onboarded());
    await _openSettings(tester);

    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();

    expect(auth.signOutCalls, 1);
    expect(find.text('Sign in to your account'), findsOneWidget);
  });

  group('account deletion', () {
    testWidgets(
      'the dialog explains the 30-day read-only period and can be dismissed without effect',
      (tester) async {
        final profile = _onboarded();
        await pumpApp(
          tester,
          auth: FakeAuthRepository(initialUser: _signedIn),
          profile: profile,
        );
        await _openSettings(tester);

        await tester.tap(find.text('Delete account'));
        await tester.pumpAndSettle();
        final dialog = find.byType(AlertDialog);
        expect(
          find.descendant(
            of: dialog,
            matching: find.textContaining('read-only for 30 days'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: dialog,
            matching: find.textContaining('permanently deleted'),
          ),
          findsOneWidget,
        );

        await tester.tap(find.text('Keep my account'));
        await tester.pumpAndSettle();

        expect(profile.requestDeletionCalls, 0);
        expect(find.text('Delete account'), findsOneWidget);
      },
    );

    testWidgets(
      'confirming schedules deletion and shows the pending banner with the date',
      (tester) async {
        final profile = _onboarded();
        await pumpApp(
          tester,
          auth: FakeAuthRepository(initialUser: _signedIn),
          profile: profile,
        );
        await _openSettings(tester);

        await tester.tap(find.text('Delete account'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete after 30 days'));
        await tester.pumpAndSettle();

        expect(profile.requestDeletionCalls, 1);
        expect(find.text('Account deletion scheduled'), findsOneWidget);
        expect(find.textContaining('Dec 29, 2026'), findsOneWidget);
        expect(find.text('Delete account'), findsNothing);
      },
    );

    testWidgets('a failure to schedule is reported and nothing changes', (
      tester,
    ) async {
      final profile = _onboarded()
        ..deletionFailure = const ProfileFailure('Cannot reach FinPilot.');
      await pumpApp(
        tester,
        auth: FakeAuthRepository(initialUser: _signedIn),
        profile: profile,
      );
      await _openSettings(tester);

      await tester.tap(find.text('Delete account'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete after 30 days'));
      await tester.pumpAndSettle();

      expect(find.text('Cannot reach FinPilot.'), findsOneWidget);
      expect(find.text('Account deletion scheduled'), findsNothing);
      expect(find.text('Delete account'), findsOneWidget);
    });

    testWidgets(
      'a pending deletion is announced on home and can be cancelled there',
      (tester) async {
        final profile = _onboarded(
          deletion: FakeProfileRepository.scheduledDate,
        );
        await pumpApp(
          tester,
          auth: FakeAuthRepository(initialUser: _signedIn),
          profile: profile,
        );

        expect(find.text('Account deletion scheduled'), findsOneWidget);
        expect(find.textContaining('read-only'), findsOneWidget);

        await tester.tap(find.text('Cancel deletion'));
        await tester.pumpAndSettle();

        expect(profile.cancelDeletionCalls, 1);
        expect(find.text('Account deletion scheduled'), findsNothing);
      },
    );

    testWidgets('settings offers cancel instead of delete while pending', (
      tester,
    ) async {
      final profile = _onboarded(deletion: FakeProfileRepository.scheduledDate);
      await pumpApp(
        tester,
        auth: FakeAuthRepository(initialUser: _signedIn),
        profile: profile,
      );
      await _openSettings(tester);

      expect(find.text('Delete account'), findsNothing);
      expect(find.text('Cancel deletion'), findsOneWidget);
    });
  });
}
