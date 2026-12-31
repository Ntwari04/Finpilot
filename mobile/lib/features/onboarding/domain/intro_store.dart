/// Whether this phone has already shown the introduction. It is about the phone, not an account.
abstract class IntroStore {
  Future<bool> read();

  Future<void> markSeen();
}
