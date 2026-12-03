import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../app/router_redirect.dart';
import '../../../shared/money/money.dart';
import '../domain/report.dart';
import 'reports_providers.dart';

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
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        if (r != null) ...[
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
            for (final l in r.spending)
              _LineTile(line: l, kind: ReportKind.spending, month: month),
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
              _LineTile(line: l, kind: ReportKind.income, month: month),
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
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Income received'),
                Text(report.income.format()),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [const Text('Spent'), Text(report.spent.format())],
            ),
            const Divider(),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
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
  });

  final ReportLine line;
  final ReportKind kind;
  final DateTime month;

  @override
  Widget build(BuildContext context) {
    final entries = line.entryCount == 1
        ? '1 entry'
        : '${line.entryCount} entries';
    return ListTile(
      contentPadding: EdgeInsets.zero,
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
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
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
                          color: theme.colorScheme.primary,
                        ),
                        const SizedBox(height: 2),
                        _TrendBar(
                          label: 'Spent',
                          amount: p.spent,
                          most: most,
                          color: theme.colorScheme.tertiary,
                        ),
                      ],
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
