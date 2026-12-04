import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../../../core/errors/data_failure.dart';
import '../domain/app_notification.dart';

class SupabaseNotificationsRepository implements NotificationsRepository {
  SupabaseNotificationsRepository(this._client);

  final sb.SupabaseClient _client;

  Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } catch (e) {
      throw mapDataError(e);
    }
  }

  @override
  Future<int> generate() => _guard(() async {
    final result = await _client.rpc('generate_my_notifications');
    return (result as num).toInt();
  });

  @override
  Future<NotificationInbox> inbox() => _guard(() async {
    final result = await _client.rpc('get_notifications');
    return NotificationInbox.fromJson(Map<String, dynamic>.from(result as Map));
  });

  @override
  Future<void> markRead(String id) =>
      _guard(() => _client.rpc('mark_notification_read', params: {'p_id': id}));

  @override
  Future<void> markAllRead() =>
      _guard(() => _client.rpc('mark_all_notifications_read'));

  @override
  Future<NotificationPreferences> preferences() => _guard(() async {
    final result = await _client.rpc('get_notification_preferences');
    return NotificationPreferences.fromJson(
      Map<String, dynamic>.from(result as Map),
    );
  });

  @override
  Future<void> savePreferences(NotificationPreferences p) => _guard(
    () => _client.rpc(
      'set_notification_preferences',
      params: {
        'p_bills_enabled': p.billsEnabled,
        'p_debts_enabled': p.debtsEnabled,
        'p_goals_enabled': p.goalsEnabled,
        'p_budgets_enabled': p.budgetsEnabled,
        'p_income_enabled': p.incomeEnabled,
        'p_lead_days': p.leadDays,
        'p_quiet_hours_enabled': p.quietHoursEnabled,
        'p_quiet_start': p.quietStart,
        'p_quiet_end': p.quietEnd,
      },
    ),
  );
}
