import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/presentation/auth_providers.dart';
import '../domain/savings_goal.dart';

/// Supplied in `main()` (real Supabase) or by tests (fakes).
final goalsRepositoryProvider = Provider<GoalsRepository>(
  (ref) =>
      throw UnimplementedError('goalsRepositoryProvider must be overridden'),
);

/// Every goal with its progress, as computed by the database.
final goalsProvider = FutureProvider.autoDispose<GoalsOverview>((ref) async {
  final user = await ref.watch(authUserProvider.future);
  if (user == null) {
    return GoalsOverview(today: DateTime.now(), goals: const []);
  }
  return ref.watch(goalsRepositoryProvider).overview();
});

/// One goal's history, newest first.
final goalContributionsProvider = FutureProvider.autoDispose
    .family<List<GoalContribution>, String>((ref, goalId) async {
      final user = await ref.watch(authUserProvider.future);
      if (user == null) return const [];
      return ref.watch(goalsRepositoryProvider).contributions(goalId);
    });

/// Transfers a contribution to this goal could be based on.
final linkableTransfersProvider = FutureProvider.autoDispose
    .family<List<LinkableTransfer>, String>((ref, goalId) async {
      final user = await ref.watch(authUserProvider.future);
      if (user == null) return const [];
      return ref.watch(goalsRepositoryProvider).linkableTransfers(goalId);
    });

/// Refreshes everything that depends on goals.
void refreshGoals(WidgetRef ref) {
  ref.invalidate(goalsProvider);
  ref.invalidate(goalContributionsProvider);
  ref.invalidate(linkableTransfersProvider);
}
