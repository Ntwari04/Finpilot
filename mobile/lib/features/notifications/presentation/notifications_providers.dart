import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/presentation/auth_providers.dart';
import '../domain/app_notification.dart';

/// Supplied in `main()` (real Supabase) or by tests (fakes).
final notificationsRepositoryProvider = Provider<NotificationsRepository>(
  (ref) => throw UnimplementedError(
    'notificationsRepositoryProvider must be overridden',
  ),
);

/// The inbox. Any reminders that have become due are created first; if that fails (for example offline) the
/// existing inbox is still shown.
final notificationInboxProvider = FutureProvider.autoDispose<NotificationInbox>(
  (ref) async {
    final user = await ref.watch(authUserProvider.future);
    if (user == null) return const NotificationInbox(unread: 0, items: []);
    final repo = ref.watch(notificationsRepositoryProvider);
    try {
      await repo.generate();
    } catch (_) {
      // The inbox below is still worth showing.
    }
    return repo.inbox();
  },
);

/// How many reminders are unread, for the badge. Zero while loading or if it could not be read.
final unreadNotificationsProvider = Provider.autoDispose<int>(
  (ref) => ref.watch(notificationInboxProvider).asData?.value.unread ?? 0,
);

final notificationPreferencesProvider =
    FutureProvider.autoDispose<NotificationPreferences>((ref) async {
      final user = await ref.watch(authUserProvider.future);
      if (user == null) return const NotificationPreferences();
      return ref.watch(notificationsRepositoryProvider).preferences();
    });
