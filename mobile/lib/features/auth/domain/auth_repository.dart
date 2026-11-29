/// The signed-in person, as far as the UI needs to know.
class AuthUser {
  const AuthUser({required this.id, this.email});

  final String id;
  final String? email;
}

enum SignUpResult {
  /// The account exists and a session started.
  signedIn,

  /// The account must be confirmed by email first (or already exists; the two are deliberately not
  /// distinguished so sign-up cannot be used to discover registered emails).
  confirmationRequired,
}

enum AuthFailureCode {
  invalidCredentials,
  emailNotConfirmed,
  rateLimited,
  network,
  weakPassword,
  unknown,
}

/// A failure that is safe to show to the person using the app.
class AuthFailure implements Exception {
  const AuthFailure(this.code, this.message);

  final AuthFailureCode code;
  final String message;

  @override
  String toString() => 'AuthFailure($code)';
}

abstract class AuthRepository {
  AuthUser? get currentUser;

  /// Emits the current user first (null when signed out), then every change.
  Stream<AuthUser?> authStateChanges();

  Future<void> signIn({required String email, required String password});

  Future<SignUpResult> signUp({
    required String email,
    required String password,
    required String fullName,
  });

  /// Always completes normally for a well-formed request, whether or not the email is registered.
  Future<void> sendPasswordReset(String email);

  Future<void> signOut();
}
