import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../accounts/presentation/accounts_providers.dart';
import '../../transactions/presentation/entry_sheet.dart';
import '../../transactions/presentation/entry_tile.dart';
import '../../transactions/presentation/transactions_providers.dart';

/// The newest few entries, from the same list the Activity tab shows. Nothing appears until there is one.
class RecentActivityCard extends ConsumerWidget {
  const RecentActivityCard({super.key, this.onSeeAll});

  final VoidCallback? onSeeAll;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entries =
        ref.watch(activityProvider(null)).asData?.value.entries ?? const [];
    if (entries.isEmpty) return const SizedBox.shrink();
    final accounts = ref.watch(accountsProvider).asData?.value ?? const [];
    final names = {for (final a in accounts) a.id: a.name};

    return Card(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 8, 8, 0),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      'Recent activity',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                ),
                TextButton(onPressed: onSeeAll, child: const Text('See all')),
              ],
            ),
          ),
          for (final (i, entry) in entries.take(4).indexed) ...[
            if (i > 0) const Divider(height: 1),
            EntryTile(
              entry: entry,
              accountNames: names,
              showAccount: true,
              onTap: () =>
                  showEntrySheet(context, entry: entry, accountNames: names),
            ),
          ],
        ],
      ),
    );
  }
}
