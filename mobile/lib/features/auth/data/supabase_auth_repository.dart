import 'dart:async';
import 'dart:io';

import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../domain/auth_repository.dart';

class SupabaseAuthRepository implements AuthRepository {
  SupabaseAuthRepository(this._client);

  final sb.SupabaseClient _client;

  static AuthUser? _map(sb.User? user) =>
      user == null ? null : AuthUser(id: user.id, email: user.email);

  @override
  AuthUser? get currentUser => _map(_client.auth.currentUser);

  @override
  Stream<AuthUser?> authStateChanges() async* {
    yield currentUser;
    yield* _client.auth.onAuthStateChange
        .map((state) => _map(state.session?.user))
        .distinct((a, b) => a?.id == b?.id);
  }

  @override
  Future<void> signIn({required String email, required String password}) async {
    try {
      await _client.auth.signInWithPassword(
        email: email.trim(),
        password: password,
      );
    } catch (e) {
      throw mapAuthError(e);
    }
  }

  @override
  Future<SignUpResult> signUp({
    required String email,
    required String password,
    required String fullName,
  }) async {
    try {
      final response = await _client.auth.signUp(
        email: email.trim(),
        password: password,
        data: {'full_name': fullName.trim()},
      );
      return response.session != null
          ? SignUpResult.signedIn
          : SignUpResult.confirmationRequired;
    } catch (e) {
      final failure = mapAuthError(e);
      // "User already registered" must look the same as a normal sign-up needing confirmation.
      if (e is sb.AuthApiException &&
          (e.code == 'user_already_exists' || e.code == 'email_exists')) {
        return SignUpResult.confirmationRequired;
      }
      throw failure;
    }
  }

  @override
  Future<void> sendPasswordReset(String email) async {
    try {
      await _client.auth.resetPasswordForEmail(email.trim());
    } catch (e) {
      final failure = mapAuthError(e);
      // Only surface problems the person can act on; never reveal whether the email exists.
      if (failure.code == AuthFailureCode.network ||
          failure.code == AuthFailureCode.rateLimited) {
        throw failure;
      }
    }
  }

  @override
  Future<void> signOut() async {
    try {
      await _client.auth.signOut();
    } catch (e) {
      throw mapAuthError(e);
    }
  }
}

/// Turns a Supabase / network exception into a message that is safe to display. Never includes the
/// original message, which can echo request details.
AuthFailure mapAuthError(Object error) {
  if (error is AuthFailure) return error;

  if (error is SocketException ||
      error is TimeoutException ||
      error is sb.AuthRetryableFetchException) {
    return const AuthFailure(
      AuthFailureCode.network,
      'Cannot reach FinPilot. Check your connection and try again.',
    );
  }

  if (error is sb.AuthWeakPasswordException) {
    return const AuthFailure(
      AuthFailureCode.weakPassword,
      'Choose a stronger password.',
    );
  }

  if (error is sb.AuthApiException) {
    switch (error.code) {
      case 'invalid_credentials':
        return const AuthFailure(
          AuthFailureCode.invalidCredentials,
          'Email or password is incorrect.',
        );
      case 'email_not_confirmed':
        return const AuthFailure(
          AuthFailureCode.emailNotConfirmed,
          'Confirm your email address, then sign in.',
        );
      case 'over_request_rate_limit':
      case 'over_email_send_rate_limit':
        return const AuthFailure(
          AuthFailureCode.rateLimited,
          'Too many attempts. Wait a few minutes and try again.',
        );
      case 'weak_password':
        return const AuthFailure(
          AuthFailureCode.weakPassword,
          'Choose a stronger password.',
        );
      case 'signup_disabled':
        return const AuthFailure(
          AuthFailureCode.unknown,
          'Sign-ups are closed. Use Sign in.',
        );
    }
    if (error.statusCode == '429') {
      return const AuthFailure(
        AuthFailureCode.rateLimited,
        'Too many attempts. Wait a few minutes and try again.',
      );
    }
  }

  return const AuthFailure(
    AuthFailureCode.unknown,
    'Something went wrong. Please try again.',
  );
}
