import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../app/design_tokens.dart';
import '../../../app/router_redirect.dart';
import '../../../shared/money/money.dart';
import '../../../shared/widgets/charts.dart';
import '../../../shared/widgets/surfaces.dart';
import '../domain/report.dart';
import 'reports_providers.dart';
import '../../../shared/widgets/label_value_row.dart';
import '../../../shared/widgets/safe_padding.dart';

/// Where the month's money went and came from, with every line opening the entries behind it.
/// The database computes every figure; this screen only shows them.
class ReportsScreen extends ConsumerWidget {
  const ReportsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final month = ref.watch(reportMonthProvider);
    final report = ref.watch(monthReportProvider(month));

    return Scaffold(
      appBar: AppBar(title: const Text('Reports')),
      body: Column(
        children: [
          _MonthSelector(month: month),
          Expanded(
            child: report.when(
              loading: () => const Center(
                child: CircularProgressIndicator(
                  semanticsLabel: 'Loading report',
                ),
              ),
              error: (_, _) => Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('This report could not be loaded.'),
                    const SizedBox(height: 12),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(160, 48),
                      ),
                      onPressed: () =>
                          ref.invalidate(monthReportProvider(month)),
                      child: const Text('Try again'),
                    ),
                  ],
                ),
              ),
              data: (r) => RefreshIndicator(
                onRefresh: () async {
                  ref.invalidate(monthReportProvider(month));
                  ref.invalidate(trendProvider);
                  try {
                    await ref.read(monthReportProvider(month).future);
                  } catch (_) {
                    // The error state is shown by the screen itself.
                  }
                },
                child: _Body(report: r, month: month),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MonthSelector extends ConsumerWidget {
  const _MonthSelector({required this.month});

  final DateTime month;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(reportMonthProvider.notifier);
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

class _Body extends StatelessWidget {
  const _Body({required this.report, required this.month});

  final MonthReport? report;
  final DateTime month;

  @override
  Widget build(BuildContext context) {
    final r = report;
    final theme = Theme.of(context);
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(
        16,
        8,
        16,
        32,
      ).plusBottomInset(context),
      children: [
        if (r != null) ...[
          _OverviewCard(report: r),
          const SizedBox(height: 8),
          _SummaryCard(report: r),
          const SizedBox(height: 16),
          if (r.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text('Nothing was recorded this month.'),
            ),
          if (r.spending.isNotEmpty) ...[
            Semantics(
              header: true,
              child: Text(
                'Where the money went',
                style: theme.textTheme.titleMedium,
              ),
            ),
            const SizedBox(height: 4),
            for (final (i, l) in r.spending.indexed)
              _LineTile(
                line: l,
                kind: ReportKind.spending,
                month: month,
                accent: _accents[i % _accents.length],
              ),
            const SizedBox(height: 16),
          ],
          if (r.incomeSources.isNotEmpty) ...[
            Semantics(
              header: true,
              child: Text(
                'Where it came from',
                style: theme.textTheme.titleMedium,
              ),
            ),
            const SizedBox(height: 4),
            for (final l in r.incomeSources)
              _LineTile(
                line: l,
                kind: ReportKind.income,
                month: month,
                accent: AppColors.primary,
              ),
            const SizedBox(height: 16),
          ],
        ],
        const _TrendSection(),
      ],
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({required this.report});

  final MonthReport report;

  String? _comparison() {
    final change = report.spentChange;
    if (report.spent.amount == 0 && report.previousSpent.amount == 0) {
      return null;
    }
    if (change == 0) return 'You spent the same as the month before.';
    final amount = Money(change.abs()).format();
    return change > 0
        ? 'You spent $amount more than the month before.'
        : 'You spent $amount less than the month before.';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final net = report.net.amount;
    final comparison = _comparison();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LabelValueRow(
              children: [
                const Text('Income received'),
                Text(report.income.format()),
              ],
            ),
            const SizedBox(height: 4),
            LabelValueRow(
              children: [const Text('Spent'), Text(report.spent.format())],
            ),
            const Divider(),
            LabelValueRow(
              children: [
                Text(
                  net >= 0 ? 'Received less spent' : 'Spent more than received',
                  style: theme.textTheme.labelLarge,
                ),
                Text(
                  Money(net.abs()).format(),
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: net < 0 ? theme.colorScheme.error : null,
                  ),
                ),
              ],
            ),
            if (comparison != null) ...[
              const SizedBox(height: 8),
              Text(comparison, style: theme.textTheme.bodySmall),
            ],
          ],
        ),
      ),
    );
  }
}

class _LineTile extends StatelessWidget {
  const _LineTile({
    required this.line,
    required this.kind,
    required this.month,
    required this.accent,
  });

  final ReportLine line;
  final ReportKind kind;
  final DateTime month;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final entries = line.entryCount == 1
        ? '1 entry'
        : '${line.entryCount} entries';
    return Card(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.center,
            colors: [accent.withValues(alpha: 0.14), Colors.transparent],
          ),
        ),
        child: ListTile(
          title: Row(
            children: [
              Expanded(child: Text(line.displayName)),
              Text(line.amount.format()),
            ],
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LinearProgressIndicator(
                  color: accent,
                  value: (line.sharePercent / 100).clamp(0.0, 1.0),
                  semanticsLabel:
                      '${line.displayName}, ${line.sharePercent} percent',
                ),
                const SizedBox(height: 4),
                Text('${line.sharePercent}% of the total, $entries'),
              ],
            ),
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => context.push(
            Routes.reportEntries(
              month: month,
              kind: kind.dbValue,
              categoryId: line.categoryId,
              name: line.displayName,
            ),
          ),
        ),
      ),
    );
  }
}

const _accents = [AppColors.primary, AppColors.amber, AppColors.lime];

/// The month's headline: how much of the income was spent, over a six-month chart of both.
class _OverviewCard extends ConsumerWidget {
  const _OverviewCard({required this.report});

  final MonthReport report;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final points = ref.watch(trendProvider).asData?.value ?? const [];
    final income = report.income.amount;
    final percent = income <= 0
        ? null
        : (report.spent.amount * 100 / income).round();
    final hasChart = points.any(
      (p) => p.income.amount > 0 || p.spent.amount > 0,
    );
    if (percent == null && !hasChart) return const SizedBox.shrink();

    return Appear(
      child: GlowCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Text(
                    'Spending overview',
                    style: theme.textTheme.titleLarge,
                  ),
                ),
                if (percent != null)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text('$percent%', style: theme.textTheme.headlineMedium),
                      Text(
                        'of income spent',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: AppColors.textMuted,
                        ),
                      ),
                    ],
                  ),
              ],
            ),
            if (hasChart) ...[
              const SizedBox(height: 16),
              TrendLineChart(
                labels: [
                  for (final p in points) DateFormat.MMM().format(p.month),
                ],
                summary:
                    'Line chart of income and spending over the last ${points.length} months. '
                    'The figures are listed below under Last 6 months.',
                series: [
                  ChartSeries(
                    label: 'Money in',
                    color: AppColors.amber,
                    filled: false,
                    values: [
                      for (final p in points) p.income.amount.toDouble(),
                    ],
                  ),
                  ChartSeries(
                    label: 'Money out',
                    color: AppColors.primary,
                    values: [for (final p in points) p.spent.amount.toDouble()],
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _TrendSection extends ConsumerWidget {
  const _TrendSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final trend = ref.watch(trendProvider);
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text('Last 6 months', style: theme.textTheme.titleMedium),
        ),
        const SizedBox(height: 8),
        trend.when(
          loading: () => const Center(
            child: CircularProgressIndicator(semanticsLabel: 'Loading trend'),
          ),
          error: (_, _) => Row(
            children: [
              const Expanded(child: Text('The trend could not be loaded.')),
              TextButton(
                onPressed: () => ref.invalidate(trendProvider),
                child: const Text('Try again'),
              ),
            ],
          ),
          data: (points) {
            var most = 0;
            for (final p in points) {
              if (p.income.amount > most) most = p.income.amount;
              if (p.spent.amount > most) most = p.spent.amount;
            }
            return Column(
              children: [
                for (final p in points)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            DateFormat.yMMM().format(p.month),
                            style: theme.textTheme.labelLarge,
                          ),
                          const SizedBox(height: 4),
                          _TrendBar(
                            label: 'Income',
                            amount: p.income,
                            most: most,
                            color: theme.colorScheme.tertiary,
                          ),
                          const SizedBox(height: 2),
                          _TrendBar(
                            label: 'Spent',
                            amount: p.spent,
                            most: most,
                            color: theme.colorScheme.primary,
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _TrendBar extends StatelessWidget {
  const _TrendBar({
    required this.label,
    required this.amount,
    required this.most,
    required this.color,
  });

  final String label;
  final Money amount;
  final int most;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final fraction = most <= 0
        ? 0.0
        : (amount.amount / most).clamp(0.0, 1.0).toDouble();
    return Row(
      children: [
        SizedBox(width: 56, child: Text(label)),
        Expanded(
          child: ExcludeSemantics(
            child: LinearProgressIndicator(value: fraction, color: color),
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 110,
          child: Text(amount.format(), textAlign: TextAlign.end),
        ),
      ],
    );
  }
}
