import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../app/router_redirect.dart';
import '../../../shared/money/money.dart';
import '../../../shared/widgets/charts.dart';
import '../../../shared/widgets/surfaces.dart';
import '../../bills/presentation/bills_providers.dart';
import '../../debts/presentation/debts_providers.dart';
import '../../detections/domain/detected_transaction.dart';
import '../../detections/presentation/detections_providers.dart';
import '../../goals/presentation/goals_providers.dart';
import '../../profile/presentation/profile_providers.dart';
import '../../transactions/domain/ledger.dart';
import '../../transactions/presentation/transactions_providers.dart';
import '../domain/budget.dart';
import 'budget_editors.dart';
import 'budget_providers.dart';
import '../../../shared/widgets/label_value_row.dart';
import '../../../shared/widgets/safe_padding.dart';

/// The monthly plan: what came in, where it is assigned, and how much of each category is used.
class PlanTab extends ConsumerWidget {
  const PlanTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final month = ref.watch(budgetMonthProvider);
    final status = ref.watch(budgetStatusProvider(month));

    return Column(
      children: [
        _MonthSelector(month: month),
        Expanded(
          child: status.when(
            loading: () => const Center(
              child: CircularProgressIndicator(semanticsLabel: 'Loading plan'),
            ),
            error: (_, _) => Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('The plan could not be loaded.'),
                  const SizedBox(height: 12),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(160, 48),
                    ),
                    onPressed: () => ref.invalidate(budgetStatusProvider),
                    child: const Text('Try again'),
                  ),
                ],
              ),
            ),
            data: (s) => RefreshIndicator(
              onRefresh: () async {
                ref.invalidate(budgetStatusProvider(month));
                ref.invalidate(detectedProvider);
                try {
                  await ref.read(budgetStatusProvider(month).future);
                } catch (_) {
                  // The screen shows the error state itself; the refresh gesture just ends.
                }
              },
              child: _PlanBody(status: s),
            ),
          ),
        ),
      ],
    );
  }
}

class _MonthSelector extends ConsumerWidget {
  const _MonthSelector({required this.month});

  final DateTime month;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(budgetMonthProvider.notifier);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Previous month',
            icon: const Icon(Icons.chevron_left),
            onPressed: notifier.previous,
          ),
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                DateFormat.yMMMM().format(month),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
          ),
          IconButton(
            tooltip: 'Next month',
            icon: const Icon(Icons.chevron_right),
            onPressed: notifier.next,
          ),
        ],
      ),
    );
  }
}

class _PlanBody extends ConsumerWidget {
  const _PlanBody({required this.status});

  final BudgetStatus status;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final readOnly = ref.watch(readOnlyProvider);

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(
        16,
        8,
        16,
        96,
      ).plusBottomInset(context),
      children: [
        _SummaryCard(status: status, readOnly: readOnly),
        const SizedBox(height: 12),
        _ScheduleCard(month: status.month),
        const SizedBox(height: 8),
        const _GoalsCard(),
        const SizedBox(height: 8),
        const _DebtsCard(),
        const SizedBox(height: 8),
        const _ReportsCard(),
        const SizedBox(height: 8),
        const _AiCard(),
        const _DetectedCard(),
        const SizedBox(height: 16),
        Semantics(
          header: true,
          child: Text('Where it goes', style: theme.textTheme.titleMedium),
        ),
        const SizedBox(height: 8),
        if (status.categories.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'Nothing is assigned yet. Add a category and decide how much of this month\'s money goes to it.',
            ),
          )
        else
          for (final c in status.categories)
            _CategoryTile(category: c, status: status, readOnly: readOnly),
        if (status.unbudgeted.isNotEmpty) ...[
          const SizedBox(height: 16),
          Semantics(
            header: true,
            child: Text(
              'Spent without a budget',
              style: theme.textTheme.titleMedium,
            ),
          ),
          for (final u in status.unbudgeted)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(u.name),
              subtitle: const Text('No money set aside for this category'),
              trailing: Text(u.spent.format()),
              onTap: readOnly
                  ? null
                  : () => showAllocationEditor(
                      context,
                      ref,
                      status: status,
                      categoryId: u.categoryId,
                      categoryName: u.name,
                      current: Money.zero,
                    ),
            ),
        ],
        if (status.uncategorisedSpent.amount != 0) ...[
          const SizedBox(height: 16),
          Card(
            child: ListTile(
              title: const Text('Uncategorised spending'),
              subtitle: const Text(
                'Open an entry in Activity and choose its category to see where it went.',
              ),
              trailing: Text(status.uncategorisedSpent.format()),
            ),
          ),
        ],
        const SizedBox(height: 16),
        Text(
          'Total spent this month: ${status.totalSpent.format()}',
          style: theme.textTheme.bodySmall,
        ),
      ],
    );
  }
}

/// A link to the Bills screen, with what the schedules expect this month. A forecast, never received income.
class _ScheduleCard extends ConsumerWidget {
  const _ScheduleCard({required this.month});

  final DateTime month;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final schedule = ref.watch(monthScheduleProvider(month)).asData?.value;
    final subtitle = (schedule == null || schedule.isEmpty)
        ? 'Nothing scheduled this month. Add bills and regular income to see what is due.'
        : 'Expected this month: income ${schedule.scheduledIncome.format()}, '
              'bills ${schedule.scheduledBills.format()}. A forecast, not money received.';
    return Card(
      child: ListTile(
        leading: const IconBubble(Icons.event_repeat),
        title: const Text('Bills and regular income'),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => context.push(Routes.bills),
      ),
    );
  }
}

/// A link to the savings goals, with a short summary. Goals are plans; they never change a balance.
class _GoalsCard extends ConsumerWidget {
  const _GoalsCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final goals = ref.watch(goalsProvider).asData?.value.active;
    final subtitle = (goals == null || goals.isEmpty)
        ? 'Save towards something with a target and a date.'
        : '${goals.length == 1 ? '1 goal' : '${goals.length} goals'}: '
              '${Money(goals.fold(0, (a, g) => a + g.saved.amount)).format()} set aside of '
              '${Money(goals.fold(0, (a, g) => a + g.target.amount)).format()}.';
    return Card(
      child: ListTile(
        leading: const IconBubble(Icons.savings_outlined),
        title: const Text('Savings goals'),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => context.push(Routes.goals),
      ),
    );
  }
}

/// A link to the debts, with what is still owed. A debt payment is an ordinary expense.
class _AiCard extends StatelessWidget {
  const _AiCard();

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        leading: const IconBubble(Icons.auto_awesome_outlined),
        title: const Text('AI Manager'),
        subtitle: const Text(
          'Suggestions for your entries. Nothing changes until you approve.',
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => context.push(Routes.aiManager),
      ),
    );
  }
}

/// Shown only when something detected on the phone is waiting. While the feature is off nothing is ever waiting,
/// so nothing appears.
class _DetectedCard extends ConsumerWidget {
  const _DetectedCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final waiting = ref
        .watch(detectedProvider(DetectionStatus.pending))
        .asData
        ?.value;
    if (waiting == null || waiting.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Card(
        child: ListTile(
          leading: const IconBubble(Icons.sms_outlined),
          title: const Text('Detected transactions'),
          subtitle: Text(
            waiting.length == 1
                ? '1 is waiting for you. It is not in your balance yet.'
                : '${waiting.length} are waiting for you. They are not in your balances yet.',
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => context.push(Routes.detected),
        ),
      ),
    );
  }
}

class _ReportsCard extends StatelessWidget {
  const _ReportsCard();

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        leading: const IconBubble(Icons.bar_chart_outlined),
        title: const Text('Reports'),
        subtitle: const Text(
          'See where your money went, month by month, and the entries behind each total.',
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => context.push(Routes.reports),
      ),
    );
  }
}

class _DebtsCard extends ConsumerWidget {
  const _DebtsCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final overview = ref.watch(debtsProvider).asData?.value;
    final active = overview?.active ?? const [];
    final subtitle = active.isEmpty
        ? 'Track what you owe and the payments you make.'
        : '${active.length == 1 ? '1 debt' : '${active.length} debts'}: '
              '${overview!.totalOwed.format()} still owed.';
    return Card(
      child: ListTile(
        leading: const IconBubble(Icons.account_balance_outlined),
        title: const Text('Debts'),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => context.push(Routes.debts),
      ),
    );
  }
}

class _SummaryCard extends ConsumerWidget {
  const _SummaryCard({required this.status, required this.readOnly});

  final BudgetStatus status;
  final bool readOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final left = status.unallocated;

    // What share of the money available to plan already has a job (zero-based budgeting aims for all of it).
    final available = status.available.amount;
    final assigned = available <= 0 ? 0.0 : status.allocated.amount / available;

    return GlowCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (available > 0) ...[
            Center(
              child: RingGauge(
                fraction: assigned,
                center: '${(assigned * 100).round()}%',
                summary: '${(assigned * 100).round()} percent assigned',
                color: left.isNegative
                    ? theme.colorScheme.error
                    : theme.colorScheme.primary,
                size: 128,
              ),
            ),
            const SizedBox(height: 16),
          ],
          if (status.isPlanning) ...[
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.tertiaryContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                'Planning with an expected income of ${status.plannedIncome?.format() ?? Money.zero.format()}. '
                'This is a forecast, not money you have. It is not counted as received.',
                style: TextStyle(color: theme.colorScheme.onTertiaryContainer),
              ),
            ),
            const SizedBox(height: 12),
          ],
          _Line('Received this month', status.receivedIncome.format()),
          const SizedBox(height: 4),
          _Line('Assigned to categories', status.allocated.format()),
          const Divider(height: 24),
          Semantics(
            liveRegion: true,
            child: LabelValueRow(
              children: [
                Text(
                  left.isNegative ? 'Over-assigned by' : 'Left to assign',
                  style: theme.textTheme.titleMedium,
                ),
                Text(
                  Money(left.amount.abs()).format(),
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: left.isNegative ? theme.colorScheme.error : null,
                  ),
                ),
              ],
            ),
          ),
          if (left.isNegative)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                status.isPlanning
                    ? 'More is assigned than the expected income. Lower a category or raise the expected income.'
                    : 'More is assigned than has been received. Lower a category; you cannot raise one until it fits.',
                style: theme.textTheme.bodySmall,
              ),
            )
          else if (!status.isPlanning && status.receivedIncome.amount == 0)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'Nothing has been received this month yet. Assign money once income arrives, or plan with an expected income.',
                style: theme.textTheme.bodySmall,
              ),
            ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: status.isPlanning
                ? TextButton(
                    onPressed: readOnly
                        ? null
                        : () => switchToReceivedIncome(context, ref, status),
                    child: const Text('Use received income instead'),
                  )
                : TextButton(
                    onPressed: readOnly
                        ? null
                        : () => showPlanningEditor(context, ref, status),
                    child: const Text('Plan with expected income'),
                  ),
          ),
        ],
      ),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    children: [
      Flexible(child: Text(label)),
      Text(value),
    ],
  );
}

class _CategoryTile extends ConsumerWidget {
  const _CategoryTile({
    required this.category,
    required this.status,
    required this.readOnly,
  });

  final BudgetCategory category;
  final BudgetStatus status;
  final bool readOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final remaining = category.remaining;
    final over = category.overspent;

    return Card(
      child: InkWell(
        onTap: readOnly
            ? null
            : () => showAllocationEditor(
                context,
                ref,
                status: status,
                categoryId: category.categoryId,
                categoryName: category.name,
                current: category.allocated,
              ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      category.name,
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                  Text(
                    over
                        ? '${Money(remaining.amount.abs()).format()} over'
                        : '${remaining.format()} left',
                    style: TextStyle(
                      color: over ? theme.colorScheme.error : null,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Semantics(
                label:
                    '${category.spent.format()} of ${category.allocated.format()} used',
                excludeSemantics: true,
                child: LinearProgressIndicator(
                  value: category.usedFraction,
                  minHeight: 8,
                  borderRadius: BorderRadius.circular(4),
                  color: over ? theme.colorScheme.error : null,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '${category.spent.format()} of ${category.allocated.format()}',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The "Add category" button on the Plan tab.
class PlanFab extends ConsumerWidget {
  const PlanFab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final readOnly = ref.watch(readOnlyProvider);
    return FloatingActionButton.extended(
      onPressed: readOnly ? null : () => showAddCategorySheet(context, ref),
      icon: const Icon(Icons.add),
      label: const Text('Add category'),
    );
  }
}

/// Expense categories a budget can use.
List<Category> expenseCategories(List<Category> all) => [
  for (final c in all)
    if (c.kind == CategoryKind.expense) c,
];

/// Re-reads everything that depends on categories, income and spending.
void refreshBudgets(WidgetRef ref) {
  ref.invalidate(budgetStatusProvider);
  ref.invalidate(categoriesProvider);
}
