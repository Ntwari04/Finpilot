import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../app/router_redirect.dart';
import '../../profile/presentation/profile_providers.dart';
import '../domain/savings_goal.dart';
import 'goals_providers.dart';
import '../../../shared/widgets/states.dart';
import '../../../shared/widgets/surfaces.dart';
import '../../../shared/widgets/safe_padding.dart';

/// Savings goals: a target, how much has been set aside, and what would be needed each month.
/// A goal is a plan; setting money aside here does not move money between accounts.
class GoalsScreen extends ConsumerWidget {
  const GoalsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final goals = ref.watch(goalsProvider);
    final readOnly = ref.watch(readOnlyProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Savings goals')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: readOnly ? null : () => context.push(Routes.goalNew),
        icon: const Icon(Icons.add),
        label: const Text('Add goal'),
      ),
      body: goals.when(
        loading: () => const Center(
          child: CircularProgressIndicator(semanticsLabel: 'Loading goals'),
        ),
        error: (_, _) => ErrorState(
          'Goals could not be loaded.',
          onRetry: () => ref.invalidate(goalsProvider),
        ),
        data: (o) => RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(goalsProvider);
            try {
              await ref.read(goalsProvider.future);
            } catch (_) {
              // The error state is shown by the screen itself.
            }
          },
          child: _Body(overview: o),
        ),
      ),
    );
  }
}

class _Body extends StatelessWidget {
  const _Body({required this.overview});

  final GoalsOverview overview;

  @override
  Widget build(BuildContext context) {
    final active = overview.active;
    final archived = [
      for (final g in overview.goals)
        if (g.isArchived) g,
    ];

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(
        16,
        8,
        16,
        96,
      ).plusBottomInset(context),
      children: [
        if (overview.goals.isEmpty)
          const EmptyState(
            'No goals yet. Add something you are saving for, with a target and, if you like, a date. '
            'Setting money aside for a goal is a plan: it does not move money between your accounts.',
          ),
        for (final g in active) GoalCard(goal: g),
        if (archived.isNotEmpty) ...[
          const SectionHeader('Archived'),
          for (final g in archived) GoalCard(goal: g),
        ],
      ],
    );
  }
}

/// What is said about a goal's date, in words.
String goalDateText(SavingsGoal g) {
  if (g.isComplete) return 'Goal reached';
  final date = g.targetDate;
  if (date == null) return 'No target date';
  final formatted = DateFormat.yMMMd().format(date);
  if (g.isOverdue) return 'Target date passed ($formatted)';
  final days = g.daysLeft ?? 0;
  final left = days == 0
      ? 'due today'
      : (days == 1 ? '1 day left' : '$days days left');
  final needed = g.monthlyNeeded;
  return needed == null
      ? 'Target $formatted, $left'
      : 'Target $formatted, $left. About ${needed.format()} a month.';
}

class GoalCard extends StatelessWidget {
  const GoalCard({super.key, required this.goal});

  final SavingsGoal goal;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final g = goal;
    return Card(
      margin: const EdgeInsets.only(top: 8),
      child: InkWell(
        onTap: () => context.push(Routes.goal(g.id)),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  IconBubble(
                    g.isComplete ? Icons.check : Icons.savings_outlined,
                    size: 40,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(g.name, style: theme.textTheme.titleMedium),
                  ),
                  Text(
                    '${g.percent}%',
                    style: theme.textTheme.titleMedium,
                    semanticsLabel: '${g.percent} percent',
                  ),
                ],
              ),
              const SizedBox(height: 14),
              LinearProgressIndicator(
                value: g.fraction,
                minHeight: 8,
                semanticsLabel: '${g.name} progress, ${g.percent} percent',
              ),
              const SizedBox(height: 8),
              Text('${g.saved.format()} of ${g.target.format()}'),
              const SizedBox(height: 2),
              Text(
                goalDateText(g),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: g.isOverdue ? theme.colorScheme.error : null,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
