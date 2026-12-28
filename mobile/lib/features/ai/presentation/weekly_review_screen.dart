import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../app/design_tokens.dart';
import '../../../app/router_redirect.dart';
import '../domain/weekly_review.dart';
import 'ai_providers.dart';
import '../../../shared/widgets/states.dart';
import '../../../shared/widgets/safe_padding.dart';

/// The weekly review. Every sentence is written by the database from its own figures, labelled as recorded,
/// forecast, something to check, or a limit of the data, and says how many records it rests on.
/// It only reads: nothing here changes an entry.
class WeeklyReviewScreen extends ConsumerStatefulWidget {
  const WeeklyReviewScreen({super.key});

  @override
  ConsumerState<WeeklyReviewScreen> createState() => _WeeklyReviewScreenState();
}

class _WeeklyReviewScreenState extends ConsumerState<WeeklyReviewScreen> {
  /// Null means the latest finished week.
  DateTime? _week;

  @override
  Widget build(BuildContext context) {
    final review = ref.watch(weeklyReviewProvider(_week));

    return Scaffold(
      appBar: AppBar(title: const Text('Weekly review')),
      body: review.when(
        loading: () => const Center(
          child: CircularProgressIndicator(semanticsLabel: 'Loading review'),
        ),
        error: (_, _) => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('The review could not be loaded.'),
              const SizedBox(height: 12),
              FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size(160, 48)),
                onPressed: () => ref.invalidate(weeklyReviewProvider(_week)),
                child: const Text('Try again'),
              ),
            ],
          ),
        ),
        data: (r) {
          if (r == null) return const SizedBox.shrink();
          return RefreshIndicator(
            onRefresh: () async {
              ref.invalidate(weeklyReviewProvider(_week));
              try {
                await ref.read(weeklyReviewProvider(_week).future);
              } catch (_) {
                // The error state is shown by the screen itself.
              }
            },
            child: _Body(
              review: r,
              onPrevious: () => setState(() => _week = r.previousWeekStart),
              onNext: r.nextWeekStart == null
                  ? null
                  : () => setState(() => _week = r.nextWeekStart),
            ),
          );
        },
      ),
    );
  }
}

class _Body extends StatelessWidget {
  const _Body({
    required this.review,
    required this.onPrevious,
    required this.onNext,
  });

  final WeeklyReview review;
  final VoidCallback onPrevious;
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final limits = review.withLabel(FindingLabel.uncertain);
    final facts = review.withLabel(FindingLabel.actual);
    final checks = review.withLabel(FindingLabel.check);
    final ahead = review.withLabel(FindingLabel.forecast);

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(
        16,
        8,
        16,
        32,
      ).plusBottomInset(context),
      children: [
        Row(
          children: [
            IconButton(
              tooltip: 'Earlier week',
              icon: const Icon(Icons.chevron_left),
              onPressed: onPrevious,
            ),
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  review.title,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleMedium,
                ),
              ),
            ),
            IconButton(
              tooltip: 'Later week',
              icon: const Icon(Icons.chevron_right),
              onPressed: onNext,
            ),
          ],
        ),
        if (review.dataThrough != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              'Based on entries up to ${DateFormat.yMMMd().format(review.dataThrough!)}.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
          ),
        _Section(
          title: 'Limits of this review',
          label: 'Limited data',
          findings: limits,
          color: theme.colorScheme.tertiary,
        ),
        _Section(
          title: 'What happened',
          label: 'Recorded',
          findings: facts,
          color: theme.colorScheme.primary,
        ),
        _Section(
          title: 'Worth checking',
          label: 'Check',
          findings: checks,
          color: theme.colorScheme.error,
        ),
        _Section(
          title: 'Coming up',
          label: 'Forecast',
          findings: ahead,
          color: AppColors.lime,
        ),
        const SizedBox(height: 8),
        Text(
          'Recorded means it is in your accounts. A forecast is what is scheduled or expected, not money you have '
          'received or paid. This review only reads your records and changes nothing.',
          style: theme.textTheme.bodySmall,
        ),
      ],
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({
    required this.title,
    required this.label,
    required this.findings,
    required this.color,
  });

  final String title;
  final String label;
  final List<Finding> findings;
  final Color color;

  @override
  Widget build(BuildContext context) {
    if (findings.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SectionHeader(title),
          for (final f in findings)
            SizedBox(
              width: double.infinity,
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      StatusPill(label, color: color),
                      const SizedBox(height: 8),
                      Text(f.text),
                      if (f.evidence.description != null)
                        Text(
                          f.evidence.description!,
                          style: theme.textTheme.bodySmall,
                        ),
                      ..._actions(context, f),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  List<Widget> _actions(BuildContext context, Finding f) {
    final target = switch (f.kind) {
      'uncategorised' => (label: 'Review suggestions', route: Routes.aiManager),
      'overdue_bills' ||
      'upcoming_bills' ||
      'upcoming_income' => (label: 'Open bills', route: Routes.bills),
      'upcoming_debts' => (label: 'Open debts', route: Routes.debts),
      'over_budget' => (label: 'Open reports', route: Routes.reports),
      _ => null,
    };
    if (target == null) return const [];
    return [
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton(
          onPressed: () => context.push(target.route),
          child: Text(target.label),
        ),
      ),
    ];
  }
}
