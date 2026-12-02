import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/errors/data_failure.dart';
import '../../accounts/presentation/accounts_providers.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../bills/presentation/bills_providers.dart';
import '../../budgets/presentation/budget_providers.dart';
import '../domain/ledger.dart';
import '../domain/transactions_repository.dart';

const kActivityPageSize = 30;

/// Supplied in `main()` (real Supabase) or by tests (fakes).
final transactionsRepositoryProvider = Provider<TransactionsRepository>(
  (ref) => throw UnimplementedError(
    'transactionsRepositoryProvider must be overridden',
  ),
);

final categoriesProvider = FutureProvider.autoDispose<List<Category>>((
  ref,
) async {
  final user = await ref.watch(authUserProvider.future);
  if (user == null) return const [];
  return ref.watch(transactionsRepositoryProvider).categories();
});

/// Refreshes everything that depends on the ledger: balances and every activity list.
void invalidateLedger(WidgetRef ref) {
  ref.invalidate(accountsProvider);
  ref.invalidate(activityProvider);
  ref.invalidate(budgetStatusProvider);
  ref.invalidate(recurringOverviewProvider);
  ref.invalidate(monthScheduleProvider);
}

class ActivityState {
  const ActivityState({
    required this.entries,
    required this.hasMore,
    this.loadingMore = false,
    this.loadMoreError,
  });

  final List<LedgerEntry> entries;
  final bool hasMore;
  final bool loadingMore;

  /// Set when loading the next page failed; the entries already shown are kept.
  final String? loadMoreError;

  ActivityState copyWith({
    List<LedgerEntry>? entries,
    bool? hasMore,
    bool? loadingMore,
    String? loadMoreError,
    bool clearError = false,
  }) => ActivityState(
    entries: entries ?? this.entries,
    hasMore: hasMore ?? this.hasMore,
    loadingMore: loadingMore ?? this.loadingMore,
    loadMoreError: clearError ? null : (loadMoreError ?? this.loadMoreError),
  );
}

/// Pages through the activity list with a keyset cursor, so entries posted while scrolling cannot cause
/// repeats or gaps. The argument is an account id, or null for all accounts.
class ActivityController extends AsyncNotifier<ActivityState> {
  ActivityController(this.accountId);

  final String? accountId;

  @override
  Future<ActivityState> build() async {
    final user = await ref.watch(authUserProvider.future);
    if (user == null) return const ActivityState(entries: [], hasMore: false);
    final page = await ref
        .watch(transactionsRepositoryProvider)
        .page(accountId: accountId, limit: kActivityPageSize);
    return ActivityState(entries: page.entries, hasMore: page.hasMore);
  }

  Future<void> loadMore() async {
    final current = state.asData?.value;
    if (current == null || !current.hasMore || current.loadingMore) return;

    state = AsyncData(current.copyWith(loadingMore: true, clearError: true));
    try {
      final page = await ref
          .read(transactionsRepositoryProvider)
          .page(
            accountId: accountId,
            after: LedgerCursor.after(current.entries.last),
            limit: kActivityPageSize,
          );
      state = AsyncData(
        ActivityState(
          entries: [...current.entries, ...page.entries],
          hasMore: page.hasMore,
        ),
      );
    } on DataFailure catch (e) {
      state = AsyncData(
        current.copyWith(loadingMore: false, loadMoreError: e.message),
      );
    }
  }
}

final activityProvider =
    AsyncNotifierProvider.family<ActivityController, ActivityState, String?>(
      ActivityController.new,
    );
