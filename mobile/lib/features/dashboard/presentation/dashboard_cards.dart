import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/router_redirect.dart';
import '../../../app/design_tokens.dart';
import '../../../shared/money/money.dart';
import '../../../shared/widgets/charts.dart';
import '../../../shared/widgets/surfaces.dart';
import '../../bills/presentation/bills_providers.dart';
import '../../budgets/presentation/budget_providers.dart';
import '../../debts/presentation/debts_providers.dart';
import '../../goals/presentation/goals_providers.dart';
import '../../notifications/presentation/notifications_providers.dart';
import '../domain/upcoming.dart';
import '../../../shared/widgets/label_value_row.dart';

/// Each card loads on its own, so one that fails never hides the others. Every figure is computed by the database.

class _CardError extends StatelessWidget {
  const _CardError({
    required this.title,
    required this.message,
    required this.onRetry,
  });

  final String title;
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(message),
            TextButton(onPressed: onRetry, child: const Text('Try again')),
          ],
        ),
      ),
    );
  }
}

/// Income received and spending so far this month.
class ThisMonthCard extends ConsumerWidget {
  const ThisMonthCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final month = firstOfMonthNow();
    final status = ref.watch(budgetStatusProvider(month));
    final theme = Theme.of(context);
    return status.when(
      loading: () => const Card(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: Center(
            child: CircularProgressIndicator(semanticsLabel: 'Loading month'),
          ),
        ),
      ),
      error: (_, _) => _CardError(
        title: 'This month',
        message: 'This month could not be loaded.',
        onRetry: () => ref.invalidate(budgetStatusProvider(month)),
      ),
      data: (s) {
        final left = s.receivedIncome.amount - s.totalSpent.amount;
        final received = s.receivedIncome.amount;
        final used = received <= 0 ? 0.0 : s.totalSpent.amount / received;
        return GlowCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        'This month',
                        style: theme.textTheme.titleLarge,
                      ),
                    ),
                  ),
                  if (received > 0)
                    RingGauge(
                      fraction: used,
                      center: '${(used * 100).round()}%',
                      summary:
                          '${(used * 100).round()} percent of income spent',
                      color: used > 1 ? AppColors.error : AppColors.primary,
                      size: 76,
                    ),
                ],
              ),
              const SizedBox(height: 12),
              LabelValueRow(
                children: [
                  const Text('Income received'),
                  Text(s.receivedIncome.format()),
                ],
              ),
              const SizedBox(height: 4),
              LabelValueRow(
                children: [const Text('Spent'), Text(s.totalSpent.format())],
              ),
              const Divider(),
              LabelValueRow(
                children: [
                  Text(
                    left >= 0
                        ? 'Received less spent'
                        : 'Spent more than received',
                    style: theme.textTheme.labelLarge,
                  ),
                  Text(
                    Money(left.abs()).format(),
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: left < 0 ? theme.colorScheme.error : null,
                    ),
                  ),
                ],
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => context.push(Routes.reports),
                  child: const Text('See where it went'),
                ),
              ),
              if (s.exists && s.overAllocated) ...[
                const SizedBox(height: 8),
                Text(
                  'Your plan assigns ${Money(s.allocated.amount - s.available.amount).format()} more than is available.',
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

DateTime firstOfMonthNow() {
  final now = DateTime.now();
  return DateTime(now.year, now.month);
}

/// Overdue and upcoming bills, expected income and debt payments, soonest first.
class ComingUpCard extends ConsumerWidget {
  const ComingUpCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final recurring = ref.watch(recurringOverviewProvider);
    final debts = ref.watch(debtsProvider);
    final theme = Theme.of(context);

    if (recurring.isLoading || debts.isLoading) {
      return const Card(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: Center(
            child: CircularProgressIndicator(
              semanticsLabel: 'Loading coming up',
            ),
          ),
        ),
      );
    }
    if (recurring.hasError && debts.hasError) {
      return _CardError(
        title: 'Coming up',
        message: 'Bills and payments could not be loaded.',
        onRetry: () {
          ref.invalidate(recurringOverviewProvider);
          ref.invalidate(debtsProvider);
        },
      );
    }
    final items = buildUpcoming(
      recurring: recurring.asData?.value,
      debts: debts.asData?.value,
    );
    final partial = recurring.hasError || debts.hasError;

    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Semantics(
                header: true,
                child: Text('Coming up', style: theme.textTheme.titleMedium),
              ),
            ),
            if (items.isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: Text('Nothing is due in the next two weeks.'),
              ),
            for (final i in items)
              ListTile(
                leading: IconBubble(switch (i.kind) {
                  UpcomingKind.bill => Icons.receipt_long_outlined,
                  UpcomingKind.income => Icons.payments_outlined,
                  UpcomingKind.debt => Icons.account_balance_outlined,
                }),
                title: Text(i.title),
                subtitle: Text(
                  [
                    if (i.amount != null && i.amount!.amount > 0)
                      i.kind == UpcomingKind.debt
                          ? 'Minimum ${i.amount!.format()}'
                          : (i.kind == UpcomingKind.income
                                ? '${i.amount!.format()} expected'
                                : '${i.amount!.format()} to pay'),
                    i.whenText,
                  ].join(', '),
                  style: i.isOverdue
                      ? TextStyle(color: theme.colorScheme.error)
                      : null,
                ),
                onTap: () => context.push(
                  i.kind == UpcomingKind.debt
                      ? Routes.debt(i.entityId)
                      : Routes.bills,
                ),
              ),
            if (partial)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  'Some of this could not be loaded.',
                  style: theme.textTheme.bodySmall,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Savings goals, debts and reminders at a glance, each opening its own screen.
class ProgressCard extends ConsumerWidget {
  const ProgressCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final goals = ref.watch(goalsProvider).asData?.value.active ?? const [];
    final debts = ref.watch(debtsProvider).asData?.value;
    final owing = debts?.active ?? const [];
    final unread = ref.watch(unreadNotificationsProvider);

    if (goals.isEmpty && owing.isEmpty && unread == 0) {
      return const SizedBox.shrink();
    }
    return Card(
      child: Column(
        children: [
          if (goals.isNotEmpty)
            ListTile(
              leading: const IconBubble(Icons.savings_outlined),
              title: const Text('Savings goals'),
              subtitle: Text(
                '${goals.length == 1 ? '1 goal' : '${goals.length} goals'}: '
                '${Money(goals.fold(0, (a, g) => a + g.saved.amount)).format()} set aside of '
                '${Money(goals.fold(0, (a, g) => a + g.target.amount)).format()}.',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.push(Routes.goals),
            ),
          if (owing.isNotEmpty)
            ListTile(
              leading: const IconBubble(Icons.account_balance_outlined),
              title: const Text('Debts'),
              subtitle: Text(
                '${owing.length == 1 ? '1 debt' : '${owing.length} debts'}: '
                '${debts!.totalOwed.format()} still owed.',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.push(Routes.debts),
            ),
          if (unread > 0)
            ListTile(
              leading: const IconBubble(Icons.notifications_outlined),
              title: const Text('Reminders'),
              subtitle: Text(
                unread == 1
                    ? '1 reminder is unread.'
                    : '$unread reminders are unread.',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.push(Routes.notifications),
            ),
        ],
      ),
    );
  }
}
