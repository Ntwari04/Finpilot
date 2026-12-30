// ignore_for_file: deprecated_member_use
import 'package:firebase_messaging/firebase_messaging.dart';

import '../domain/push.dart';

// firebase_messaging 17 marks getToken, onTokenRefresh and deleteToken as deprecated in favour of register() and
// onRegistered, which give a Firebase Installation ID. The sender (send-push, FCM HTTP v1) targets the classic FCM
// token, so these calls stay until the sender is moved to installation IDs and tested on a real phone.
/// The phone side of push, through Firebase Cloud Messaging. Messages are a generic copy of an in-app reminder; the
/// app never shows or stores amounts or names from a push, and the reminder itself lives in the inbox.
class FirebasePushService implements PushService {
  FirebasePushService([FirebaseMessaging? messaging])
    : _messaging = messaging ?? FirebaseMessaging.instance;

  final FirebaseMessaging _messaging;

  @override
  bool get isAvailable => true;

  @override
  Future<PushPermission> requestPermission() async {
    final settings = await _messaging.requestPermission();
    return switch (settings.authorizationStatus) {
      AuthorizationStatus.authorized ||
      AuthorizationStatus.provisional => PushPermission.granted,
      _ => PushPermission.denied,
    };
  }

  @override
  Future<String?> currentToken() async {
    try {
      return await _messaging.getToken();
    } catch (_) {
      // No Google Play services or no connection right now: the caller treats null as "try again later".
      return null;
    }
  }

  @override
  Stream<String> get tokenRefreshes => _messaging.onTokenRefresh;

  @override
  Future<void> forgetToken() => _messaging.deleteToken();

  @override
  Stream<PushTap> get taps => FirebaseMessaging.onMessageOpenedApp
      .map((message) => PushTap.fromData(message.data))
      .where((tap) => tap != null)
      .cast<PushTap>();

  @override
  Future<PushTap?> launchTap() async {
    try {
      final message = await _messaging.getInitialMessage();
      return message == null ? null : PushTap.fromData(message.data);
    } catch (_) {
      return null;
    }
  }
}
