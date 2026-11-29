import 'dart:async';

import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/profile/domain/profile_repository.dart';

/// In-memory [AuthRepository] for tests. Signing in or up with the accepted password starts a session.
class FakeAuthRepository implements AuthRepository {
  FakeAuthRepository({AuthUser? initialUser}) : _user = initialUser;

  AuthUser? _user;
  final _changes = StreamController<AuthUser?>.broadcast();

  AuthFailure? signInFailure;
  AuthFailure? signUpFailure;
  AuthFailure? resetFailure;
  SignUpResult signUpResult = SignUpResult.signedIn;

  final List<({String email, String password})> signInCalls = [];
  final List<({String email, String password, String fullName})> signUpCalls =
      [];
  final List<String> resetCalls = [];
  int signOutCalls = 0;

  @override
  AuthUser? get currentUser => _user;

  @override
  Stream<AuthUser?> authStateChanges() async* {
    yield _user;
    yield* _changes.stream;
  }

  void _set(AuthUser? user) {
    _user = user;
    _changes.add(user);
  }

  @override
  Future<void> signIn({required String email, required String password}) async {
    signInCalls.add((email: email, password: password));
    if (signInFailure != null) throw signInFailure!;
    _set(AuthUser(id: 'user-1', email: email.trim()));
  }

  @override
  Future<SignUpResult> signUp({
    required String email,
    required String password,
    required String fullName,
  }) async {
    signUpCalls.add((email: email, password: password, fullName: fullName));
    if (signUpFailure != null) throw signUpFailure!;
    if (signUpResult == SignUpResult.signedIn) {
      _set(AuthUser(id: 'user-1', email: email.trim()));
    }
    return signUpResult;
  }

  @override
  Future<void> sendPasswordReset(String email) async {
    resetCalls.add(email);
    if (resetFailure != null) throw resetFailure!;
  }

  @override
  Future<void> signOut() async {
    signOutCalls++;
    _set(null);
  }
}

/// In-memory [ProfileRepository] for tests.
class FakeProfileRepository implements ProfileRepository {
  FakeProfileRepository({Profile? profile, this.fetchFails = false})
    : profile =
          profile ??
          const Profile(
            id: 'user-1',
            fullName: 'Aline Uwase',
            onboardingCompleted: false,
          );

  Profile? profile;
  bool fetchFails;
  ProfileFailure? deletionFailure;
  ProfileFailure? onboardingFailure;

  int fetchCalls = 0;
  int completeOnboardingCalls = 0;
  int requestDeletionCalls = 0;
  int cancelDeletionCalls = 0;

  static final scheduledDate = DateTime(2026, 12, 29);

  @override
  Future<Profile?> fetch() async {
    fetchCalls++;
    if (fetchFails) throw const ProfileFailure('offline');
    return profile;
  }

  @override
  Future<void> completeOnboarding() async {
    completeOnboardingCalls++;
    if (onboardingFailure != null) throw onboardingFailure!;
    final p = profile!;
    profile = Profile(
      id: p.id,
      fullName: p.fullName,
      onboardingCompleted: true,
      deletionScheduledFor: p.deletionScheduledFor,
    );
  }

  @override
  Future<DateTime> requestDeletion() async {
    requestDeletionCalls++;
    if (deletionFailure != null) throw deletionFailure!;
    final p = profile!;
    profile = Profile(
      id: p.id,
      fullName: p.fullName,
      onboardingCompleted: p.onboardingCompleted,
      deletionScheduledFor: scheduledDate,
    );
    return scheduledDate;
  }

  @override
  Future<void> cancelDeletion() async {
    cancelDeletionCalls++;
    final p = profile!;
    profile = Profile(
      id: p.id,
      fullName: p.fullName,
      onboardingCompleted: p.onboardingCompleted,
    );
  }
}
