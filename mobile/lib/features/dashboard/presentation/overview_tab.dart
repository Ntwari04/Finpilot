import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/router_redirect.dart';
import '../../../shared/money/money.dart';
import '../../accounts/presentation/accounts_providers.dart';
import '../../bills/presentation/bills_providers.dart';
import '../../budgets/presentation/budget_providers.dart';
import '../../debts/presentation/debts_providers.dart';
import '../../goals/presentation/goals_providers.dart';
import '../../notifications/presentation/notifications_providers.dart';
import '../../outbox/presentation/pending_widgets.dart';
import '../../profile/presentation/profile_providers.dart';
import '../../settings/presentation/deletion_banner.dart';
import 'dashboard_cards.dart';

class OverviewTab extends ConsumerWidget {
  const OverviewTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = ref.watch(profileProvider).asData?.value;
    final accounts = ref.watch(accountsProvider);
    final readOnly = ref.watch(readOnlyProvider);
    final theme = Theme.of(context);
    final name = (profile?.fullName ?? '').trim();

    final list = accounts.asData?.value ?? const [];
    final total = list.fold<Money>(Money.zero, (sum, a) => sum + a.balance);
    final overdrawn = list.where((a) => a.isOverdrawn).toList();

    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(accountsProvider);
        ref.invalidate(budgetStatusProvider);
        ref.invalidate(recurringOverviewProvider);
        ref.invalidate(debtsProvider);
        ref.invalidate(goalsProvider);
        ref.invalidate(notificationInboxProvider);
        try {
          await ref.read(accountsProvider.future);
        } catch (_) {
          // The card shows the error state itself; the refresh gesture just ends.
        }
      },
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          if (profile?.deletionScheduledFor != null) const DeletionBanner(),
          const PendingSyncBanner(),
          Text(
            name.isEmpty ? 'Welcome' : 'Welcome, $name',
            style: theme.textTheme.headlineSmall,
          ),
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: accounts.when(
                loading: () => const Center(
                  child: CircularProgressIndicator(
                    semanticsLabel: 'Loading balances',
                  ),
                ),
                error: (_, _) => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Balances could not be loaded.'),
                    TextButton(
                      onPressed: () => ref.invalidate(accountsProvider),
                      child: const Text('Try again'),
                    ),
                  ],
                ),
                data: (_) => list.isEmpty
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'No accounts yet',
                            style: theme.textTheme.titleMedium,
                          ),
                          const SizedBox(height: 8),
                          const Text(
                            'Add an account to start tracking where your money is.',
                          ),
                          const SizedBox(height: 12),
                          FilledButton(
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(200, 48),
                            ),
                            onPressed: readOnly
                                ? null
                                : () => context.push(Routes.accountNew),
                            child: const Text('Add an account'),
                          ),
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Total across ${list.length} ${list.length == 1 ? 'account' : 'accounts'}',
                            style: theme.textTheme.labelLarge,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            total.format(),
                            style: theme.textTheme.headlineMedium?.copyWith(
                              color: total.isNegative
                                  ? theme.colorScheme.error
                                  : null,
                            ),
                          ),
                        ],
                      ),
              ),
            ),
          ),
          if (overdrawn.isNotEmpty) ...[
            const SizedBox(height: 12),
            Card(
              color: theme.colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  overdrawn.length == 1
                      ? '${overdrawn.first.name} is overdrawn.'
                      : '${overdrawn.map((a) => a.name).join(', ')} are overdrawn.',
                  style: TextStyle(color: theme.colorScheme.onErrorContainer),
                ),
              ),
            ),
          ],
          if (list.isNotEmpty) ...[
            const SizedBox(height: 12),
            const ThisMonthCard(),
            const SizedBox(height: 12),
            const ComingUpCard(),
            const SizedBox(height: 12),
            const ProgressCard(),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 48),
                    ),
                    onPressed: readOnly
                        ? null
                        : () => context.push(Routes.transactionNew()),
                    icon: const Icon(Icons.add),
                    label: const Text('Transaction'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 48),
                    ),
                    onPressed: (readOnly || list.length < 2)
                        ? null
                        : () => context.push(Routes.transferNew()),
                    icon: const Icon(Icons.swap_horiz),
                    label: const Text('Transfer'),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
