class Profile {
  const Profile({
    required this.id,
    required this.fullName,
    required this.onboardingCompleted,
    this.deletionScheduledFor,
  });

  final String id;
  final String fullName;
  final bool onboardingCompleted;

  /// Set while the account is in its 30-day deletion grace period (read-only until then).
  final DateTime? deletionScheduledFor;

  bool get isDeletionPending => deletionScheduledFor != null;
}

/// A failure that is safe to show to the person using the app.
class ProfileFailure implements Exception {
  const ProfileFailure(this.message);

  final String message;

  @override
  String toString() => 'ProfileFailure($message)';
}

abstract class ProfileRepository {
  /// The signed-in user's profile, or null if it does not exist.
  Future<Profile?> fetch();

  Future<void> completeOnboarding();

  /// Starts the 30-day grace period. Returns the date the account will be permanently deleted.
  Future<DateTime> requestDeletion();

  /// Cancels a pending deletion. Only possible before the scheduled date.
  Future<void> cancelDeletion();
}
