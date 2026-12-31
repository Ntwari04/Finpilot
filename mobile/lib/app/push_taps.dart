import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/errors/data_failure.dart';
import '../features/notifications/presentation/notifications_providers.dart';
import '../features/profile/presentation/profile_providers.dart';
import '../features/push/domain/push.dart';
import '../features/push/presentation/push_providers.dart';
import 'router.dart';
import 'router_redirect.dart';

/// Opens the matching screen when a notification is tapped. Watched once by the app.
///
/// A tap can arrive while the app is still starting, so it waits until the splash screen is gone. It is dropped if
/// nobody is signed in: the reminder stays in that person's inbox.
final pushTapsProvider = Provider<void>((ref) {
  final router = ref.watch(routerProvider);
  final service = ref.watch(pushServiceProvider);
  PushTap? pending;
  var scheduled = false;

  Future<void> markRead(String id) async {
    if (ref.read(readOnlyProvider)) return;
    try {
      await ref.read(notificationsRepositoryProvider).markRead(id);
      ref.invalidate(notificationInboxProvider);
    } on DataFailure {
      // Opening the item matters more than marking it read.
    }
  }

  void openIfReady() {
    scheduled = false;
    final tap = pending;
    if (tap == null || !ref.mounted) return;
    final path = router.routerDelegate.currentConfiguration.uri.path;
    if (path.isEmpty || path == Routes.splash) return;
    pending = null;
    const notSignedIn = {
      Routes.welcome,
      Routes.login,
      Routes.register,
      Routes.forgotPassword,
      Routes.onboarding,
    };
    if (notSignedIn.contains(path)) return;
    router.push(Routes.forReminder(tap.entityType, tap.entityId));
    unawaited(markRead(tap.notificationId));
  }

  // Run after the router has finished its own redirect, not in the middle of it.
  void schedule() {
    if (scheduled || pending == null) return;
    scheduled = true;
    Future.microtask(openIfReady);
  }

  void receive(PushTap tap) {
    pending = tap;
    schedule();
  }

  router.routerDelegate.addListener(schedule);
  final taps = service.taps.listen(receive);
  service.launchTap().then((tap) {
    if (tap != null && ref.mounted) receive(tap);
  });
  ref.onDispose(() {
    router.routerDelegate.removeListener(schedule);
    taps.cancel();
  });
});
