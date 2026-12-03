import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../app/router_redirect.dart';
import '../domain/report.dart';
import 'reports_providers.dart';

/// The entries that make up one line of a report. They always add up to the figure that was tapped.
class ReportEntriesScreen extends ConsumerWidget {
  const ReportEntriesScreen({
    super.key,
    required this.month,
    required this.kind,
    required this.categoryId,
    required this.title,
  });

  final DateTime month;
  final ReportKind kind;
  final String? categoryId;
  final String title;

  static String typeLabel(String type) => switch (type) {
    'expense' => 'Expense',
    'fee' => 'Fee',
    'refund' => 'Refund',
    'reversal' => 'Reversal',
    'income' => 'Income',
    'interest' => 'Interest',
    _ => type,
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final key = (month: month, kind: kind, categoryId: categoryId);
    final entries = ref.watch(reportEntriesProvider(key));
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: entries.when(
        loading: () => const Center(
          child: CircularProgressIndicator(semanticsLabel: 'Loading entries'),
        ),
        error: (_, _) => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('These entries could not be loaded.'),
              const SizedBox(height: 12),
              FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size(160, 48)),
                onPressed: () => ref.invalidate(reportEntriesProvider(key)),
                child: const Text('Try again'),
              ),
            ],
          ),
        ),
        data: (e) => RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(reportEntriesProvider(key));
            try {
              await ref.read(reportEntriesProvider(key).future);
            } catch (_) {
              // The error state is shown by the screen itself.
            }
          },
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              Semantics(
                header: true,
                child: Text(
                  '${DateFormat.yMMMM().format(month)}: ${e.total.format()}',
                  style: theme.textTheme.titleMedium,
                ),
              ),
              Text(
                e.entryCount == 1 ? '1 entry' : '${e.entryCount} entries',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              if (e.items.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Text('No entries.'),
                ),
              for (final i in e.items)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    (i.description ?? '').trim().isEmpty
                        ? typeLabel(i.transactionType)
                        : i.description!,
                  ),
                  subtitle: Text(
                    [
                      i.accountName,
                      DateFormat.MMMd().format(i.date),
                      if (i.transactionType == 'refund' ||
                          i.transactionType == 'reversal')
                        typeLabel(i.transactionType),
                    ].join(', '),
                  ),
                  trailing: Text(i.amount.format()),
                  onTap: () => context.push(Routes.accountDetail(i.accountId)),
                ),
              if (e.truncated)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    'Showing the latest ${e.items.length} of ${e.entryCount} entries.',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
