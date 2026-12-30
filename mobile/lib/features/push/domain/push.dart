/// Push messages are a copy of an in-app reminder, sent to the phone so the person notices it. Everything that
/// matters is still in the app's inbox; a push only says that a reminder exists (never amounts or names).
enum PushPermission { granted, denied }

/// What a tapped notification points at: the reminder and the thing it is about. Never amounts or names.
class PushTap {
  const PushTap({
    required this.notificationId,
    required this.entityType,
    required this.entityId,
  });

  final String notificationId;
  final String entityType;
  final String entityId;

  static final _uuid = RegExp(
    r'^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$',
  );

  /// From a message's data. The ids end up in a screen address, so anything that is not a database id is dropped.
  static PushTap? fromData(Map<String, dynamic> data) {
    final id = data['notification_id'];
    final type = data['entity_type'];
    final entity = data['entity_id'];
    if (id is! String || type is! String || entity is! String) return null;
    if (!_uuid.hasMatch(id) || !_uuid.hasMatch(entity)) return null;
    return PushTap(notificationId: id, entityType: type, entityId: entity);
  }
}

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

  /// Notifications tapped while the app is in the background.
  Stream<PushTap> get taps;

  /// The notification that was tapped to start the app, if that is how it started.
  Future<PushTap?> launchTap();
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

  @override
  Stream<PushTap> get taps => const Stream.empty();

  @override
  Future<PushTap?> launchTap() async => null;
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
