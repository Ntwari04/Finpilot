import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../domain/import_models.dart';
import 'import_providers.dart';
import '../../../shared/widgets/finance_art.dart';
import '../../../shared/widgets/states.dart';
import '../../../shared/widgets/surfaces.dart';
import '../../../shared/widgets/safe_padding.dart';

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
        error: (_, _) => ErrorState(
          'Imports could not be loaded.',
          onRetry: () => ref.invalidate(importHistoryProvider(accountId)),
        ),
        data: (batches) => batches.isEmpty
            ? Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24).plusBottomInset(context),
                  child: const EmptyState(
                    art: FinanceArtKind.ledger,
                    'No imports yet. Use "Import statement" on the account to add transactions from a CSV file.',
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
                itemCount: batches.length,
                itemBuilder: (context, i) =>
                    TileCard(child: _BatchTile(batch: batches[i])),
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
    return ListTile(
      leading: IconBubble(Icons.upload_file),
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
