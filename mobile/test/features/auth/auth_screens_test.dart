import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fakes.dart';
import '../../support/pump_app.dart';

void main() {
  group('sign in', () {
    testWidgets('signed-out users land on the sign-in screen', (tester) async {
      await pumpApp(
        tester,
        auth: FakeAuthRepository(),
        profile: FakeProfileRepository(),
      );
      expect(find.text('Sign in to your account'), findsOneWidget);
    });

    testWidgets('empty form shows validation errors and calls nothing', (
      tester,
    ) async {
      final auth = FakeAuthRepository();
      await pumpApp(tester, auth: auth, profile: FakeProfileRepository());

      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await tester.pumpAndSettle();

      expect(find.text('Enter your email address.'), findsOneWidget);
      expect(find.text('Enter your password.'), findsOneWidget);
      expect(auth.signInCalls, isEmpty);
    });

    testWidgets('malformed email is rejected before any request', (
      tester,
    ) async {
      final auth = FakeAuthRepository();
      await pumpApp(tester, auth: auth, profile: FakeProfileRepository());

      await tester.enterText(field('Email'), 'not-an-email');
      await tester.enterText(field('Password'), 'whatever1');
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await tester.pumpAndSettle();

      expect(find.text('Enter a valid email address.'), findsOneWidget);
      expect(auth.signInCalls, isEmpty);
    });

    testWidgets(
      'a failed sign-in shows the safe message and keeps the typed email',
      (tester) async {
        final auth = FakeAuthRepository()
          ..signInFailure = const AuthFailure(
            AuthFailureCode.invalidCredentials,
            'Email or password is incorrect.',
          );
        await pumpApp(tester, auth: auth, profile: FakeProfileRepository());

        await tester.enterText(field('Email'), 'aline@example.rw');
        await tester.enterText(field('Password'), 'wrong-password');
        await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
        await tester.pumpAndSettle();

        expect(find.text('Email or password is incorrect.'), findsOneWidget);
        expect(find.text('aline@example.rw'), findsOneWidget);
        expect(find.text('Sign in to your account'), findsOneWidget);
      },
    );

    testWidgets('a successful sign-in leaves the sign-in screen', (
      tester,
    ) async {
      final auth = FakeAuthRepository();
      final profile = FakeProfileRepository();
      await pumpApp(tester, auth: auth, profile: profile);

      await tester.enterText(field('Email'), '  aline@example.rw ');
      await tester.enterText(field('Password'), 'correct horse');
      await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await tester.pumpAndSettle();

      expect(auth.signInCalls.single.password, 'correct horse');
      expect(find.text('Sign in to your account'), findsNothing);
      // Onboarding has not been completed yet, so that is where the router sends them.
      expect(find.text('Add your first account'), findsOneWidget);
    });

    testWidgets('the password is hidden by default and can be revealed', (
      tester,
    ) async {
      await pumpApp(
        tester,
        auth: FakeAuthRepository(),
        profile: FakeProfileRepository(),
      );

      EditableText input() => tester.widget<EditableText>(
        find.descendant(
          of: field('Password'),
          matching: find.byType(EditableText),
        ),
      );
      expect(input().obscureText, isTrue);
      await tester.tap(find.byTooltip('Show password'));
      await tester.pump();
      expect(input().obscureText, isFalse);
    });
  });

  group('register', () {
    Future<void> openRegister(WidgetTester tester) async {
      await tester.tap(
        find.widgetWithText(OutlinedButton, 'Create an account'),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('requires a name, valid email and a 10+ character password', (
      tester,
    ) async {
      final auth = FakeAuthRepository();
      await pumpApp(tester, auth: auth, profile: FakeProfileRepository());
      await openRegister(tester);

      await tester.enterText(field('Email'), 'bad');
      await tester.enterText(field('Password'), 'short');
      await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
      await tester.pumpAndSettle();

      expect(find.text('Enter your name.'), findsOneWidget);
      expect(find.text('Enter a valid email address.'), findsOneWidget);
      expect(find.text('Use at least 10 characters.'), findsOneWidget);
      expect(auth.signUpCalls, isEmpty);
    });

    testWidgets(
      'when email confirmation is needed, shows a message that does not reveal whether the email exists',
      (tester) async {
        final auth = FakeAuthRepository()
          ..signUpResult = SignUpResult.confirmationRequired;
        await pumpApp(tester, auth: auth, profile: FakeProfileRepository());
        await openRegister(tester);

        await tester.enterText(field('Full name'), 'Aline Uwase');
        await tester.enterText(field('Email'), 'aline@example.rw');
        await tester.enterText(field('Password'), 'long enough pw');
        await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
        await tester.pumpAndSettle();

        expect(auth.signUpCalls.single.fullName, 'Aline Uwase');
        expect(find.text('Check your email'), findsOneWidget);
        expect(
          find.textContaining('If this address can be used'),
          findsOneWidget,
        );
      },
    );

    testWidgets('a signed-in result moves straight on to onboarding', (
      tester,
    ) async {
      final auth = FakeAuthRepository();
      await pumpApp(tester, auth: auth, profile: FakeProfileRepository());
      await openRegister(tester);

      await tester.enterText(field('Full name'), 'Aline Uwase');
      await tester.enterText(field('Email'), 'aline@example.rw');
      await tester.enterText(field('Password'), 'long enough pw');
      await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
      await tester.pumpAndSettle();

      expect(find.text('Add your first account'), findsOneWidget);
    });

    testWidgets('a weak-password failure is shown inline', (tester) async {
      final auth = FakeAuthRepository()
        ..signUpFailure = const AuthFailure(
          AuthFailureCode.weakPassword,
          'Choose a stronger password.',
        );
      await pumpApp(tester, auth: auth, profile: FakeProfileRepository());
      await openRegister(tester);

      await tester.enterText(field('Full name'), 'Aline Uwase');
      await tester.enterText(field('Email'), 'aline@example.rw');
      await tester.enterText(field('Password'), 'password123');
      await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
      await tester.pumpAndSettle();

      expect(find.text('Choose a stronger password.'), findsOneWidget);
    });
  });

  group('forgot password', () {
    testWidgets('sends the request and shows a neutral confirmation', (
      tester,
    ) async {
      final auth = FakeAuthRepository();
      await pumpApp(tester, auth: auth, profile: FakeProfileRepository());

      await tester.tap(find.text('Forgot password?'));
      await tester.pumpAndSettle();
      await tester.enterText(field('Email'), 'aline@example.rw');
      await tester.tap(find.widgetWithText(FilledButton, 'Send reset link'));
      await tester.pumpAndSettle();

      expect(auth.resetCalls, ['aline@example.rw']);
      expect(
        find.textContaining('If an account exists for that address'),
        findsOneWidget,
      );
    });

    testWidgets('a network failure is shown so the person can retry', (
      tester,
    ) async {
      final auth = FakeAuthRepository()
        ..resetFailure = const AuthFailure(
          AuthFailureCode.network,
          'Cannot reach FinPilot. Check your connection and try again.',
        );
      await pumpApp(tester, auth: auth, profile: FakeProfileRepository());

      await tester.tap(find.text('Forgot password?'));
      await tester.pumpAndSettle();
      await tester.enterText(field('Email'), 'aline@example.rw');
      await tester.tap(find.widgetWithText(FilledButton, 'Send reset link'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Cannot reach FinPilot'), findsOneWidget);
    });
  });
}
