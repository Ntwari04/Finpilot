import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../shared/widgets/amount_text.dart';
import '../../accounts/presentation/accounts_providers.dart';
import '../../profile/presentation/profile_providers.dart';
import '../domain/outbox_item.dart';
import '../../../shared/widgets/safe_padding.dart';
import 'outbox_providers.dart';
import 'pending_widgets.dart';

/// Everything saved on this phone that has not reached the server yet, with what is happening to each entry
/// and what the person can do about it.
class OutboxScreen extends ConsumerWidget {
  const OutboxScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final outbox = ref.watch(outboxControllerProvider);
    final accounts = ref.watch(accountsProvider).asData?.value ?? const [];
    final names = {for (final a in accounts) a.id: a.name};
    final readOnly = ref.watch(readOnlyProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Waiting to be sent')),
      body: outbox.items.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'Nothing is waiting to be sent.',
                      textAlign: TextAlign.center,
                    ),
                    if (outbox.recovered) ...[
                      const SizedBox(height: 16),
                      const PendingSyncBanner(),
                    ],
                  ],
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(16).plusBottomInset(context),
              children: [
                const PendingSyncBanner(),
                const SizedBox(height: 8),
                FilledButton.icon(
                  onPressed: (outbox.syncing || readOnly)
                      ? null
                      : () => ref
                            .read(outboxControllerProvider.notifier)
                            .sendAllNow(),
                  icon: const Icon(Icons.send),
                  label: Text(outbox.syncing ? 'Sending…' : 'Send all now'),
                ),
                if (readOnly)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text(
                      'Your account is read-only while deletion is pending, so nothing can be sent.',
                    ),
                  ),
                const SizedBox(height: 8),
                for (final item in outbox.items)
                  _EntryCard(item: item, names: names, readOnly: readOnly),
              ],
            ),
    );
  }
}

String _stateText(OutboxItem item) {
  switch (item.state) {
    case OutboxState.syncing:
      return 'Sending…';
    case OutboxState.failed:
      return item.message ?? 'Could not be sent.';
    case OutboxState.needsReview:
      return 'Needs your attention: ${item.message ?? 'the server did not accept it.'}';
    case OutboxState.queued:
      final at = item.nextAttemptAt;
      if (at != null && at.isAfter(DateTime.now().toUtc())) {
        return 'Could not reach FinPilot. Will try again at ${DateFormat.jm().format(at.toLocal())}.';
      }
      return 'Waiting to be sent';
  }
}

class _EntryCard extends ConsumerWidget {
  const _EntryCard({
    required this.item,
    required this.names,
    required this.readOnly,
  });

  final OutboxItem item;
  final Map<String, String> names;
  final bool readOnly;

  Future<void> _discard(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this entry?'),
        content: const Text(
          'It has not been sent, so deleting it means it will never be recorded in FinPilot.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep it'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
              minimumSize: const Size(0, 48),
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await ref.read(outboxControllerProvider.notifier).discard(item.id);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('It could not be deleted. Please try again.'),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final busy = item.state == OutboxState.syncing;
    final accountName = names[item.accountId];
    final problem =
        item.state == OutboxState.needsReview ||
        item.state == OutboxState.failed;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    outboxEntryTitle(item, names),
                    style: theme.textTheme.titleSmall,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                SignedAmountText(item.displayEffectOn(item.accountId)),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              [
                item.kind == OutboxKind.transfer
                    ? 'Transfer'
                    : (item.type?.label ?? 'Transaction'),
                ?accountName,
                DateFormat.yMMMd().format(item.date.toLocal()),
              ].join(' · '),
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            Semantics(
              liveRegion: true,
              child: Text(
                _stateText(item),
                style: TextStyle(
                  color: problem ? theme.colorScheme.error : null,
                ),
              ),
            ),
            const SizedBox(height: 4),
            OverflowBar(
              alignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: busy ? null : () => _discard(context, ref),
                  child: const Text('Delete'),
                ),
                TextButton(
                  onPressed: (busy || readOnly)
                      ? null
                      : () => ref
                            .read(outboxControllerProvider.notifier)
                            .retry(item.id),
                  child: const Text('Retry now'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
