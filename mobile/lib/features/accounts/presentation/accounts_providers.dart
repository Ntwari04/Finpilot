import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/presentation/auth_providers.dart';
import '../domain/account.dart';
import '../domain/accounts_repository.dart';

/// Supplied in `main()` (real Supabase) or by tests (fakes).
final accountsRepositoryProvider = Provider<AccountsRepository>(
  (ref) =>
      throw UnimplementedError('accountsRepositoryProvider must be overridden'),
);

/// The signed-in user's active accounts with calculated balances. Invalidate after any ledger change.
final accountsProvider = FutureProvider.autoDispose<List<Account>>((ref) async {
  final user = await ref.watch(authUserProvider.future);
  if (user == null) return const [];
  return ref.watch(accountsRepositoryProvider).list();
});
