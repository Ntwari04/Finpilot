import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/money/money.dart';
import '../../../shared/widgets/surfaces.dart';
import '../../accounts/presentation/accounts_providers.dart';
import '../../bills/presentation/bills_providers.dart';
import '../../budgets/presentation/budget_providers.dart';
import '../../debts/presentation/debts_providers.dart';
import '../../goals/presentation/goals_providers.dart';
import '../../notifications/presentation/notifications_providers.dart';
import '../../outbox/presentation/pending_widgets.dart';
import '../../profile/presentation/profile_providers.dart';
import '../../settings/presentation/deletion_banner.dart';
import '../../../shared/widgets/safe_padding.dart';
import 'balance_hero.dart';
import 'dashboard_cards.dart';
import 'recent_activity_card.dart';

class OverviewTab extends ConsumerWidget {
  const OverviewTab({super.key, this.onSeeActivity});

  /// Opens the Activity tab from the recent entries card.
  final VoidCallback? onSeeActivity;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = ref.watch(profileProvider).asData?.value;
    final accounts = ref.watch(accountsProvider);
    final readOnly = ref.watch(readOnlyProvider);
    final theme = Theme.of(context);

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
        padding: const EdgeInsets.all(16).plusBottomInset(context),
        children: [
          if (profile?.deletionScheduledFor != null) const DeletionBanner(),
          const PendingSyncBanner(),
          Appear(
            child: BalanceHero(
              accounts: accounts,
              total: total,
              count: list.length,
              readOnly: readOnly,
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
            const Appear(order: 1, child: ThisMonthCard()),
            const SizedBox(height: 12),
            const Appear(order: 2, child: ComingUpCard()),
            const SizedBox(height: 12),
            const ProgressCard(),
            const SizedBox(height: 12),
            RecentActivityCard(onSeeAll: onSeeActivity),
          ],
        ],
      ),
    );
  }
}
