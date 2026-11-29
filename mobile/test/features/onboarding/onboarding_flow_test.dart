import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/profile/domain/profile_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fakes.dart';
import '../../support/pump_app.dart';

const _signedIn = AuthUser(id: 'user-1', email: 'aline@example.rw');

void main() {
  testWidgets('a signed-in user who has not onboarded sees the first page', (
    tester,
  ) async {
    await pumpApp(
      tester,
      auth: FakeAuthRepository(initialUser: _signedIn),
      profile: FakeProfileRepository(),
    );
    expect(find.text('See where your money is'), findsOneWidget);
    expect(find.text('Welcome, Aline Uwase'), findsNothing);
  });

  testWidgets(
    'Next walks through all three pages, then Get started completes onboarding',
    (tester) async {
      final profile = FakeProfileRepository();
      await pumpApp(
        tester,
        auth: FakeAuthRepository(initialUser: _signedIn),
        profile: profile,
      );

      expect(find.text('See where your money is'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Next'));
      await tester.pumpAndSettle();
      expect(find.text('You decide what gets recorded'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Next'));
      await tester.pumpAndSettle();
      expect(find.text('Your data stays yours'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Next'), findsNothing);

      await tester.tap(find.widgetWithText(FilledButton, 'Get started'));
      await tester.pumpAndSettle();

      expect(profile.completeOnboardingCalls, 1);
      expect(find.text('Welcome, Aline Uwase'), findsOneWidget);
    },
  );

  testWidgets('Skip also completes onboarding and reaches home', (
    tester,
  ) async {
    final profile = FakeProfileRepository();
    await pumpApp(
      tester,
      auth: FakeAuthRepository(initialUser: _signedIn),
      profile: profile,
    );

    await tester.tap(find.text('Skip'));
    await tester.pumpAndSettle();

    expect(profile.completeOnboardingCalls, 1);
    expect(find.text('Welcome, Aline Uwase'), findsOneWidget);
  });

  testWidgets('if saving fails the person stays on onboarding and sees why', (
    tester,
  ) async {
    final profile = FakeProfileRepository()
      ..onboardingFailure = const ProfileFailure('Cannot reach FinPilot.');
    await pumpApp(
      tester,
      auth: FakeAuthRepository(initialUser: _signedIn),
      profile: profile,
    );

    await tester.tap(find.text('Skip'));
    await tester.pumpAndSettle();

    expect(find.text('Cannot reach FinPilot.'), findsOneWidget);
    expect(find.text('See where your money is'), findsOneWidget);
    expect(find.text('Welcome, Aline Uwase'), findsNothing);
  });

  testWidgets('a user who already onboarded goes straight to home', (
    tester,
  ) async {
    final profile = FakeProfileRepository(
      profile: const Profile(
        id: 'user-1',
        fullName: 'Aline Uwase',
        onboardingCompleted: true,
      ),
    );
    await pumpApp(
      tester,
      auth: FakeAuthRepository(initialUser: _signedIn),
      profile: profile,
    );
    expect(find.text('Welcome, Aline Uwase'), findsOneWidget);
    expect(find.text('Your workspace is ready'), findsOneWidget);
  });

  testWidgets('the copy makes no bank-connection or SMS-reading promises', (
    tester,
  ) async {
    await pumpApp(
      tester,
      auth: FakeAuthRepository(initialUser: _signedIn),
      profile: FakeProfileRepository(),
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Next'));
    await tester.pumpAndSettle();

    expect(
      find.textContaining(
        'Nothing is read from your messages unless you choose',
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining(
        RegExp('connect(ed)? to your bank', caseSensitive: false),
      ),
      findsNothing,
    );
  });

  testWidgets(
    'if the profile cannot be loaded, the splash offers retry and sign out',
    (tester) async {
      final profile = FakeProfileRepository(fetchFails: true);
      final auth = FakeAuthRepository(initialUser: _signedIn);
      await pumpApp(tester, auth: auth, profile: profile);

      expect(find.text('We could not load your profile.'), findsOneWidget);

      profile.fetchFails = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('See where your money is'), findsOneWidget);
    },
  );

  testWidgets(
    'a missing profile row is treated as a load failure, not as onboarded',
    (tester) async {
      final profile = FakeProfileRepository()..profile = null;
      await pumpApp(
        tester,
        auth: FakeAuthRepository(initialUser: _signedIn),
        profile: profile,
      );

      expect(find.text('We could not load your profile.'), findsOneWidget);
      expect(find.text('Welcome'), findsNothing);
    },
  );

  testWidgets('sign out from the failed-profile screen returns to sign in', (
    tester,
  ) async {
    final auth = FakeAuthRepository(initialUser: _signedIn);
    await pumpApp(
      tester,
      auth: auth,
      profile: FakeProfileRepository(fetchFails: true),
    );

    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();

    expect(auth.signOutCalls, 1);
    expect(find.text('Sign in to your account'), findsOneWidget);
  });
}
