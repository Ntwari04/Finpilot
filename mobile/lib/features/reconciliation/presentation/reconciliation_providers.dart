import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/presentation/auth_providers.dart';
import '../domain/reconciliation.dart';

/// Supplied in `main()` (real Supabase) or by tests (fakes).
final reconciliationRepositoryProvider = Provider<ReconciliationRepository>(
  (ref) => throw UnimplementedError(
    'reconciliationRepositoryProvider must be overridden',
  ),
);

/// Past checks of one account, newest first. Invalidate after a new check.
final reconciliationHistoryProvider = FutureProvider.autoDispose
    .family<List<ReconciliationRun>, String>((ref, accountId) async {
      final user = await ref.watch(authUserProvider.future);
      if (user == null) return const [];
      return ref.watch(reconciliationRepositoryProvider).history(accountId);
    });
