import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../domain/import_models.dart';
import 'import_providers.dart';

final _dateFormat = DateFormat.yMMMd().add_jm();

class ImportHistoryScreen extends ConsumerWidget {
  const ImportHistoryScreen({super.key, required this.accountId});

  final String accountId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = ref.watch(importHistoryProvider(accountId));

    return Scaffold(
      appBar: AppBar(title: const Text('Imports')),
      body: history.when(
        loading: () => const Center(
          child: CircularProgressIndicator(semanticsLabel: 'Loading'),
        ),
        error: (_, _) => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Imports could not be loaded.'),
              const SizedBox(height: 12),
              FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size(160, 48)),
                onPressed: () =>
                    ref.invalidate(importHistoryProvider(accountId)),
                child: const Text('Try again'),
              ),
            ],
          ),
        ),
        data: (batches) => batches.isEmpty
            ? const Padding(
                padding: EdgeInsets.all(32),
                child: Center(
                  child: Text(
                    'No imports yet. Use "Import statement" on the account to add transactions from a CSV file.',
                    textAlign: TextAlign.center,
                  ),
                ),
              )
            : ListView.separated(
                itemCount: batches.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, i) => _BatchTile(batch: batches[i]),
              ),
      ),
    );
  }
}

class _BatchTile extends StatelessWidget {
  const _BatchTile({required this.batch});

  final ImportBatch batch;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      leading: CircleAvatar(
        backgroundColor: theme.colorScheme.secondaryContainer,
        child: Icon(
          Icons.upload_file,
          color: theme.colorScheme.onSecondaryContainer,
          semanticLabel: '',
        ),
      ),
      title: Text(batch.fileName, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        [
          _dateFormat.format(batch.createdAt),
          '${batch.importedCount} imported',
          if (batch.duplicateCount > 0) '${batch.duplicateCount} already there',
          if (batch.rejectedCount > 0) '${batch.rejectedCount} skipped',
        ].join(' · '),
      ),
      isThreeLine: true,
    );
  }
}
