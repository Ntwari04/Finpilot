import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../shared/widgets/amount_text.dart';
import '../domain/reconciliation.dart';
import 'reconciliation_providers.dart';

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
        error: (_, _) => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Balance checks could not be loaded.'),
              const SizedBox(height: 12),
              FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size(160, 48)),
                onPressed: () =>
                    ref.invalidate(reconciliationHistoryProvider(accountId)),
                child: const Text('Try again'),
              ),
            ],
          ),
        ),
        data: (runs) => runs.isEmpty
            ? const Padding(
                padding: EdgeInsets.all(32),
                child: Center(
                  child: Text(
                    'No balance checks yet. Use "Check balance" on the account to compare it with your bank or statement.',
                    textAlign: TextAlign.center,
                  ),
                ),
              )
            : ListView.separated(
                itemCount: runs.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, i) => _RunTile(run: runs[i]),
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
      leading: CircleAvatar(
        backgroundColor: theme.colorScheme.secondaryContainer,
        child: Icon(
          adjusted ? Icons.balance : Icons.check,
          color: theme.colorScheme.onSecondaryContainer,
          semanticLabel: '',
        ),
      ),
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
