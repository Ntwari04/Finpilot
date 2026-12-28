import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../shared/widgets/amount_text.dart';
import '../domain/reconciliation.dart';
import 'reconciliation_providers.dart';
import '../../../shared/widgets/finance_art.dart';
import '../../../shared/widgets/states.dart';
import '../../../shared/widgets/surfaces.dart';
import '../../../shared/widgets/safe_padding.dart';

final _dateFormat = DateFormat.yMMMd().add_jm();

class ReconciliationHistoryScreen extends ConsumerWidget {
  const ReconciliationHistoryScreen({super.key, required this.accountId});

  final String accountId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = ref.watch(reconciliationHistoryProvider(accountId));

    return Scaffold(
      appBar: AppBar(title: const Text('Balance checks')),
      body: history.when(
        loading: () => const Center(
          child: CircularProgressIndicator(semanticsLabel: 'Loading'),
        ),
        error: (_, _) => ErrorState(
          'Balance checks could not be loaded.',
          onRetry: () =>
              ref.invalidate(reconciliationHistoryProvider(accountId)),
        ),
        data: (runs) => runs.isEmpty
            ? Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24).plusBottomInset(context),
                  child: const EmptyState(
                    art: FinanceArtKind.ledger,
                    'No balance checks yet. Use "Check balance" on the account to compare it with your bank or statement.',
                  ),
                ),
              )
            : ListView.builder(
                padding: const EdgeInsets.fromLTRB(
                  16,
                  8,
                  16,
                  32,
                ).plusBottomInset(context),
                itemCount: runs.length,
                itemBuilder: (context, i) =>
                    TileCard(child: _RunTile(run: runs[i])),
              ),
      ),
    );
  }
}

class _RunTile extends StatelessWidget {
  const _RunTile({required this.run});

  final ReconciliationRun run;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final adjusted = run.status == ReconciliationStatus.adjusted;
    final reference = (run.sourceReference ?? '').trim();

    return ListTile(
      leading: IconBubble(adjusted ? Icons.balance : Icons.check),
      title: Text(
        adjusted
            ? 'Adjusted by ${SignedAmountText.format(run.difference)}'
            : 'Matched',
      ),
      subtitle: Text(
        [
          _dateFormat.format(run.createdAt),
          run.sourceLabel,
          if (reference.isNotEmpty) reference,
          'FinPilot had ${run.calculated.format()}',
        ].join(' · '),
      ),
      isThreeLine: true,
      trailing: Text(run.observed.format(), style: theme.textTheme.titleSmall),
    );
  }
}
