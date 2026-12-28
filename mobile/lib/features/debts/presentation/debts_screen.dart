import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../app/router_redirect.dart';
import '../../profile/presentation/profile_providers.dart';
import '../domain/debt.dart';
import 'debts_providers.dart';
import '../../../shared/widgets/finance_art.dart';
import '../../../shared/widgets/states.dart';
import '../../../shared/widgets/surfaces.dart';
import '../../../shared/widgets/safe_padding.dart';

/// Debts: what is still owed, what has been paid off, and when the next payment is due.
/// A payment is recorded as an ordinary expense; interest and fees never change what is owed.
class DebtsScreen extends ConsumerWidget {
  const DebtsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final debts = ref.watch(debtsProvider);
    final readOnly = ref.watch(readOnlyProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Debts')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: readOnly ? null : () => context.push(Routes.debtNew),
        icon: const Icon(Icons.add),
        label: const Text('Add debt'),
      ),
      body: debts.when(
        loading: () => const Center(
          child: CircularProgressIndicator(semanticsLabel: 'Loading debts'),
        ),
        error: (_, _) => ErrorState(
          'Debts could not be loaded.',
          onRetry: () => ref.invalidate(debtsProvider),
        ),
        data: (o) => RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(debtsProvider);
            try {
              await ref.read(debtsProvider.future);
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

  final DebtsOverview overview;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final active = overview.active;
    final archived = [
      for (final d in overview.debts)
        if (d.isArchived) d,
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
        if (overview.debts.isEmpty)
          const EmptyState(
            art: FinanceArtKind.ledger,
            'No debts yet. Add what you owe, with the balance, and, if you like, the minimum payment and the day it is due. '
            'A payment you record here is an ordinary expense in your accounts.',
          ),
        if (active.isNotEmpty)
          GlowCard(
            child: Row(
              children: [
                const IconBubble(Icons.account_balance_outlined),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    'Still owed: ${overview.totalOwed.format()}',
                    style: theme.textTheme.titleLarge,
                  ),
                ),
              ],
            ),
          ),
        for (final d in active) DebtCard(debt: d),
        if (archived.isNotEmpty) ...[
          const SectionHeader('Archived'),
          for (final d in archived) DebtCard(debt: d),
        ],
      ],
    );
  }
}

/// What is said about when the next payment is due, in words.
String debtDueText(Debt d) {
  if (d.isPaidOff) return 'Paid off';
  final date = d.nextDueDate;
  final minimum = d.minimumPayment;
  final minText = minimum == null ? '' : ' Minimum ${minimum.format()}.';
  if (date == null) {
    return minimum == null ? 'No due day' : 'Minimum ${minimum.format()}.';
  }
  final days = d.daysUntilDue ?? 0;
  final when = days == 0
      ? 'due today'
      : (days == 1 ? 'due tomorrow' : 'due in $days days');
  return 'Next payment ${DateFormat.yMMMd().format(date)}, $when.$minText';
}

class DebtCard extends StatelessWidget {
  const DebtCard({super.key, required this.debt});

  final Debt debt;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final d = debt;
    return Card(
      margin: const EdgeInsets.only(top: 8),
      child: InkWell(
        onTap: () => context.push(Routes.debt(d.id)),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  IconBubble(
                    d.isPaidOff ? Icons.check : Icons.account_balance_outlined,
                    size: 40,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(d.name, style: theme.textTheme.titleMedium),
                  ),
                  Text(
                    '${d.percent}% paid',
                    style: theme.textTheme.titleMedium,
                    semanticsLabel: '${d.percent} percent paid',
                  ),
                ],
              ),
              if (d.creditor != null)
                Text(d.creditor!, style: theme.textTheme.bodySmall),
              const SizedBox(height: 14),
              LinearProgressIndicator(
                value: d.fraction,
                minHeight: 8,
                semanticsLabel: '${d.name} paid off, ${d.percent} percent',
              ),
              const SizedBox(height: 8),
              Text(
                '${d.balance.format()} still owed of ${d.startingBalance.format()}',
              ),
              const SizedBox(height: 2),
              Text(debtDueText(d), style: theme.textTheme.bodySmall),
            ],
          ),
        ),
      ),
    );
  }
}
