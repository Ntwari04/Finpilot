import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/presentation/auth_providers.dart';
import '../domain/budget.dart';

/// Supplied in `main()` (real Supabase) or by tests (fakes).
final budgetRepositoryProvider = Provider<BudgetRepository>(
  (ref) =>
      throw UnimplementedError('budgetRepositoryProvider must be overridden'),
);

/// The month shown on the Plan tab, always the first day of a month.
class BudgetMonthNotifier extends Notifier<DateTime> {
  @override
  DateTime build() => firstOfMonth(DateTime.now());

  void previous() => state = DateTime(state.year, state.month - 1);
  void next() => state = DateTime(state.year, state.month + 1);
  void reset() => state = firstOfMonth(DateTime.now());
}

final budgetMonthProvider = NotifierProvider<BudgetMonthNotifier, DateTime>(
  BudgetMonthNotifier.new,
);

/// One month's budget as computed by the database. Invalidate after anything that changes income, spending,
/// categories or allocations.
final budgetStatusProvider = FutureProvider.autoDispose
    .family<BudgetStatus, DateTime>((ref, month) async {
      final user = await ref.watch(authUserProvider.future);
      if (user == null) {
        return BudgetStatus.fromJson({
          'month': '${month.year}-${month.month.toString().padLeft(2, '0')}-01',
        });
      }
      return ref.watch(budgetRepositoryProvider).status(month);
    });
