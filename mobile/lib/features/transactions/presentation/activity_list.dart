import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../accounts/presentation/accounts_providers.dart';
import '../../outbox/presentation/outbox_providers.dart';
import '../../outbox/presentation/pending_widgets.dart';
import 'entry_sheet.dart';
import 'entry_tile.dart';
import 'transactions_providers.dart';
import '../../../shared/widgets/states.dart';
import '../../../shared/widgets/safe_padding.dart';

/// The activity list for all accounts ([accountId] null) or one account, newest first, with a "Load more"
/// button for older entries. An optional [header] scrolls with the list.
class ActivityList extends ConsumerWidget {
  const ActivityList({
    super.key,
    this.accountId,
    this.header,
    this.emptyMessage,
  });

  final String? accountId;
  final Widget? header;
  final String? emptyMessage;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activity = ref.watch(activityProvider(accountId));
    final accounts = ref.watch(accountsProvider).asData?.value ?? const [];
    final names = {for (final a in accounts) a.id: a.name};

    // Entries saved on the phone but not sent yet are shown first, clearly marked, with any header.
    final outbox = ref.watch(outboxControllerProvider);
    final pending = accountId == null
        ? outbox.items
        : outbox.forAccount(accountId!);
    final Widget? lead = (header == null && pending.isEmpty)
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ?header,
              if (pending.isNotEmpty)
                PendingEntries(
                  items: pending,
                  names: names,
                  accountId: accountId,
                ),
            ],
          );

    Future<void> refresh() async {
      invalidateLedger(ref);
      try {
        await ref.read(activityProvider(accountId).future);
      } catch (_) {
        // The list shows the error state itself; the refresh gesture just ends.
      }
    }

    return activity.when(
      loading: () => const Center(
        child: CircularProgressIndicator(semanticsLabel: 'Loading activity'),
      ),
      error: (error, _) => ListView(
        padding: const EdgeInsets.all(24).plusBottomInset(context),
        children: [
          ?lead,
          const SizedBox(height: 24),
          const Text(
            'Activity could not be loaded.',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 12),
          Center(
            child: FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size(160, 48)),
              onPressed: () => ref.invalidate(activityProvider(accountId)),
              child: const Text('Try again'),
            ),
          ),
        ],
      ),
      data: (state) {
        final entries = state.entries;
        final extra =
            (lead == null ? 0 : 1) +
            (entries.isEmpty ? 1 : 0) +
            (state.hasMore ? 1 : 0);

        return RefreshIndicator(
          onRefresh: refresh,
          child: ListView.builder(
            physics: const AlwaysScrollableScrollPhysics(),
            itemCount: entries.length + extra,
            itemBuilder: (context, i) {
              if (lead != null) {
                if (i == 0) return lead;
                i -= 1;
              }
              if (entries.isEmpty) {
                return Padding(
                  padding: const EdgeInsets.all(32),
                  child: EmptyState(emptyMessage ?? 'No transactions yet.'),
                );
              }
              if (i < entries.length) {
                final entry = entries[i];
                return Card(
                  margin: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 4,
                  ),
                  child: EntryTile(
                    entry: entry,
                    accountNames: names,
                    showAccount: accountId == null,
                    onTap: () => showEntrySheet(
                      context,
                      entry: entry,
                      accountNames: names,
                    ),
                  ),
                );
              }
              // Extra room at the bottom so the floating button never covers the "load older" button.
              return Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
                child: Column(
                  children: [
                    if (state.loadMoreError != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          state.loadMoreError!,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    OutlinedButton(
                      onPressed: state.loadingMore
                          ? null
                          : () => ref
                                .read(activityProvider(accountId).notifier)
                                .loadMore(),
                      child: state.loadingMore
                          ? const SizedBox(
                              height: 20,
                              width: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Load older transactions'),
                    ),
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }
}
