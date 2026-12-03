import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../app/router_redirect.dart';
import '../../profile/presentation/profile_providers.dart';
import '../domain/savings_goal.dart';
import 'goals_providers.dart';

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
        error: (_, _) => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Goals could not be loaded.'),
              const SizedBox(height: 12),
              FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size(160, 48)),
                onPressed: () => ref.invalidate(goalsProvider),
                child: const Text('Try again'),
              ),
            ],
          ),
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
    final theme = Theme.of(context);
    final active = overview.active;
    final archived = [
      for (final g in overview.goals)
        if (g.isArchived) g,
    ];

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
      children: [
        if (overview.goals.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Text(
              'No goals yet. Add something you are saving for, with a target and, if you like, a date. '
              'Setting money aside for a goal is a plan: it does not move money between your accounts.',
            ),
          ),
        for (final g in active) GoalCard(goal: g),
        if (archived.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.only(top: 16, bottom: 4),
            child: Semantics(
              header: true,
              child: Text('Archived', style: theme.textTheme.titleMedium),
            ),
          ),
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
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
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
              const SizedBox(height: 8),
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
