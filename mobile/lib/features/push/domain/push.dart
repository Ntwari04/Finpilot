/// Push messages are a copy of an in-app reminder, sent to the phone so the person notices it. Everything that
/// matters is still in the app's inbox; a push only says that a reminder exists (never amounts or names).
enum PushPermission { granted, denied }

/// The phone side of push: asks permission and gives the device token. The real implementation (Firebase Cloud
/// Messaging) needs a Firebase project and is added in one place, see docs/PUSH.md; until then [NoPushService] is used
/// and the app says plainly that push is not set up.
abstract class PushService {
  /// False when this build has no push provider configured.
  bool get isAvailable;

  Future<PushPermission> requestPermission();

  /// The current device token, or null if the provider cannot give one right now.
  Future<String?> currentToken();

  /// New tokens when the provider rotates them.
  Stream<String> get tokenRefreshes;

  /// Discards the device token so this phone stops receiving messages.
  Future<void> forgetToken();
}

class NoPushService implements PushService {
  const NoPushService();

  @override
  bool get isAvailable => false;

  @override
  Future<PushPermission> requestPermission() async => PushPermission.denied;

  @override
  Future<String?> currentToken() async => null;

  @override
  Stream<String> get tokenRefreshes => const Stream.empty();

  @override
  Future<void> forgetToken() async {}
}

/// Tells FinPilot which phone belongs to the signed-in person.
abstract class PushRepository {
  Future<void> register(String token);

  Future<void> unregister(String token);
}

/// Whether the person turned push on, on this phone.
abstract class PushChoiceStore {
  Future<bool> read();

  Future<void> write(bool enabled);
}
