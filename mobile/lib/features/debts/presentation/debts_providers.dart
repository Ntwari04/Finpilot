import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/presentation/auth_providers.dart';
import '../domain/debt.dart';

/// Supplied in `main()` (real Supabase) or by tests (fakes).
final debtsRepositoryProvider = Provider<DebtsRepository>(
  (ref) =>
      throw UnimplementedError('debtsRepositoryProvider must be overridden'),
);

/// Every debt with its balance, as computed by the database.
final debtsProvider = FutureProvider.autoDispose<DebtsOverview>((ref) async {
  final user = await ref.watch(authUserProvider.future);
  if (user == null) {
    return DebtsOverview(today: DateTime.now(), debts: const []);
  }
  return ref.watch(debtsRepositoryProvider).overview();
});

/// One debt's payments, newest first.
final debtPaymentsProvider = FutureProvider.autoDispose
    .family<List<DebtPayment>, String>((ref, debtId) async {
      final user = await ref.watch(authUserProvider.future);
      if (user == null) return const [];
      return ref.watch(debtsRepositoryProvider).payments(debtId);
    });

/// Refreshes everything that depends on debts.
void refreshDebts(WidgetRef ref) {
  ref.invalidate(debtsProvider);
  ref.invalidate(debtPaymentsProvider);
}
