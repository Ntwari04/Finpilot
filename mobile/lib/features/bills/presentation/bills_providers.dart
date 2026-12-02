import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/money/money.dart';
import '../../auth/presentation/auth_providers.dart';
import '../domain/recurring.dart';

/// Supplied in `main()` (real Supabase) or by tests (fakes).
final recurringRepositoryProvider = Provider<RecurringRepository>(
  (ref) => throw UnimplementedError(
    'recurringRepositoryProvider must be overridden',
  ),
);

/// Schedules and the due dates that matter now, as computed by the database. Invalidate after anything that
/// changes a schedule or posts a payment.
final recurringOverviewProvider = FutureProvider.autoDispose<RecurringOverview>(
  (ref) async {
    final user = await ref.watch(authUserProvider.future);
    if (user == null) {
      return RecurringOverview(
        today: DateTime.now(),
        items: const [],
        occurrences: const [],
      );
    }
    return ref.watch(recurringRepositoryProvider).overview();
  },
);

/// What the schedules expect in one month (a forecast, never received income).
final monthScheduleProvider = FutureProvider.autoDispose
    .family<MonthSchedule, DateTime>((ref, month) async {
      final user = await ref.watch(authUserProvider.future);
      if (user == null) {
        return MonthSchedule(
          month: month,
          scheduledIncome: Money.zero,
          scheduledBills: Money.zero,
        );
      }
      return ref.watch(recurringRepositoryProvider).monthSchedule(month);
    });

/// Refreshes everything that depends on schedules.
void refreshRecurring(WidgetRef ref) {
  ref.invalidate(recurringOverviewProvider);
  ref.invalidate(monthScheduleProvider);
}
