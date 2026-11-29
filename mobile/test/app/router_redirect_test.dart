import 'package:finpilot/app/router_redirect.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const everywhere = [
    Routes.splash,
    Routes.login,
    Routes.register,
    Routes.forgotPassword,
    Routes.onboarding,
    Routes.home,
    Routes.settings,
  ];

  group('while the session is loading', () {
    test('everything goes to the splash screen', () {
      for (final loc in everywhere) {
        final expected = loc == Routes.splash ? isNull : equals(Routes.splash);
        expect(
          computeRedirect(
            session: SessionStatus.loading,
            onboardingCompleted: null,
            location: loc,
          ),
          expected,
          reason: loc,
        );
      }
    });
  });

  group('signed out', () {
    test('public screens are reachable', () {
      for (final loc in Routes.publicRoutes) {
        expect(
          computeRedirect(
            session: SessionStatus.signedOut,
            onboardingCompleted: null,
            location: loc,
          ),
          isNull,
        );
      }
    });

    test('every private screen sends the person to sign in', () {
      for (final loc in [
        Routes.splash,
        Routes.onboarding,
        Routes.home,
        Routes.settings,
        '/anything-else',
      ]) {
        expect(
          computeRedirect(
            session: SessionStatus.signedOut,
            onboardingCompleted: null,
            location: loc,
          ),
          Routes.login,
          reason: loc,
        );
      }
    });

    test('a stale profile value cannot unlock private screens', () {
      expect(
        computeRedirect(
          session: SessionStatus.signedOut,
          onboardingCompleted: true,
          location: Routes.home,
        ),
        Routes.login,
      );
    });
  });

  group('signed in, profile not yet known', () {
    test('waits on the splash screen', () {
      for (final loc in everywhere) {
        final expected = loc == Routes.splash ? isNull : equals(Routes.splash);
        expect(
          computeRedirect(
            session: SessionStatus.signedIn,
            onboardingCompleted: null,
            location: loc,
          ),
          expected,
          reason: loc,
        );
      }
    });
  });

  group('signed in, onboarding not completed', () {
    test('is held on onboarding', () {
      for (final loc in everywhere) {
        final expected = loc == Routes.onboarding
            ? isNull
            : equals(Routes.onboarding);
        expect(
          computeRedirect(
            session: SessionStatus.signedIn,
            onboardingCompleted: false,
            location: loc,
          ),
          expected,
          reason: loc,
        );
      }
    });
  });

  group('signed in, onboarding completed', () {
    test('leaves auth and onboarding screens for home', () {
      for (final loc in [
        Routes.splash,
        Routes.login,
        Routes.register,
        Routes.forgotPassword,
        Routes.onboarding,
      ]) {
        expect(
          computeRedirect(
            session: SessionStatus.signedIn,
            onboardingCompleted: true,
            location: loc,
          ),
          Routes.home,
          reason: loc,
        );
      }
    });

    test('app screens are left alone', () {
      for (final loc in [Routes.home, Routes.settings]) {
        expect(
          computeRedirect(
            session: SessionStatus.signedIn,
            onboardingCompleted: true,
            location: loc,
          ),
          isNull,
        );
      }
    });
  });
}
