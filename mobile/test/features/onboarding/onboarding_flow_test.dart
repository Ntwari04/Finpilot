import 'package:finpilot/features/accounts/presentation/add_account_screen.dart';
import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/dashboard/presentation/home_screen.dart';
import 'package:finpilot/features/profile/domain/profile_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fakes.dart';
import '../../support/pump_app.dart';

const _signedIn = AuthUser(id: 'user-1', email: 'aline@example.rw');

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

Future<void> _toLastSlide(WidgetTester tester) async {
  await _tap(tester, 'Next');
  await _tap(tester, 'Next');
}

void main() {
  testWidgets('a new phone goes from the introduction to a first account', (
    tester,
  ) async {
    await pumpApp(
      tester,
      auth: FakeAuthRepository(),
      profile: FakeProfileRepository(),
      introSeen: false,
    );
    expect(find.text('See where your money is'), findsOneWidget);

    await _toLastSlide(tester);
    await _tap(tester, 'Create an account');
    await tester.enterText(field('Full name'), 'Aline Uwase');
    await tester.enterText(field('Email'), 'aline@example.rw');
    await tester.enterText(field('Password'), 'long enough pw');
    await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
    await tester.pumpAndSettle();
    await _tap(tester, 'Add an account');

    expect(find.byType(AddAccountScreen), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(HomeScreen), findsOneWidget);
  });

  testWidgets('skip leads to the choice, and sign in is one tap', (
    tester,
  ) async {
    await pumpApp(
      tester,
      auth: FakeAuthRepository(),
      profile: FakeProfileRepository(),
      introSeen: false,
    );

    await _tap(tester, 'Skip');
    await _tap(tester, 'I already have an account');

    expect(find.text('Sign in to your account'), findsOneWidget);
  });

  testWidgets('back from registration returns to sign in', (tester) async {
    await pumpApp(
      tester,
      auth: FakeAuthRepository(),
      profile: FakeProfileRepository(),
      introSeen: false,
    );
    await _toLastSlide(tester);
    await _tap(tester, 'Create an account');

    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(find.text('Sign in to your account'), findsOneWidget);
  });

  testWidgets('setup can be left for later', (tester) async {
    final profile = FakeProfileRepository(
      profile: const Profile(
        id: 'user-1',
        fullName: 'Aline Uwase',
        onboardingCompleted: false,
      ),
    );
    final auth = FakeAuthRepository();
    await pumpApp(tester, auth: auth, profile: profile);
    await tester.enterText(field('Email'), 'aline@example.rw');
    await tester.enterText(field('Password'), 'long enough pw');
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pumpAndSettle();

    await _tap(tester, 'I will do it later');

    expect(find.byType(HomeScreen), findsOneWidget);
  });

  testWidgets('a signed-in user who has not onboarded is asked to set up', (
    tester,
  ) async {
    await pumpApp(
      tester,
      auth: FakeAuthRepository(initialUser: _signedIn),
      profile: FakeProfileRepository(),
    );
    expect(find.text('Add your first account'), findsOneWidget);
    expect(find.text('Welcome back'), findsNothing);
  });

  testWidgets('if saving fails the person stays on setup and sees why', (
    tester,
  ) async {
    final profile = FakeProfileRepository()
      ..onboardingFailure = const ProfileFailure('Cannot reach FinPilot.');
    await pumpApp(
      tester,
      auth: FakeAuthRepository(initialUser: _signedIn),
      profile: profile,
    );

    await tester.tap(find.text('Add an account'));
    await tester.pumpAndSettle();

    expect(find.text('Cannot reach FinPilot.'), findsOneWidget);
    expect(find.text('Add your first account'), findsOneWidget);
    expect(find.byType(AddAccountScreen), findsNothing);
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
    expect(find.text('Aline Uwase'), findsOneWidget);
    expect(find.text('No accounts yet'), findsOneWidget);
  });

  testWidgets('the copy makes no bank-connection or SMS-reading promises', (
    tester,
  ) async {
    await pumpApp(
      tester,
      auth: FakeAuthRepository(),
      profile: FakeProfileRepository(),
      introSeen: false,
    );
    await _tap(tester, 'Next');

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
      expect(find.text('Add your first account'), findsOneWidget);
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
