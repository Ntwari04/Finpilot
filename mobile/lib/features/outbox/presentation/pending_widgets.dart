import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/router_redirect.dart';
import '../../../shared/widgets/amount_text.dart';
import '../domain/outbox_item.dart';
import 'outbox_providers.dart';

/// A short card shown above lists when entries are waiting to be sent, and a warning if saved entries could
/// not be read. Nothing is shown when the outbox is empty.
class PendingSyncBanner extends ConsumerWidget {
  const PendingSyncBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final outbox = ref.watch(outboxControllerProvider);
    final theme = Theme.of(context);
    final cards = <Widget>[];

    if (outbox.recovered) {
      cards.add(
        Card(
          color: theme.colorScheme.errorContainer,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Some saved entries could not be read',
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: theme.colorScheme.onErrorContainer,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Entries waiting on this phone may have been lost. Check your recent transactions and add anything that is missing.',
                  style: TextStyle(color: theme.colorScheme.onErrorContainer),
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () => ref
                        .read(outboxControllerProvider.notifier)
                        .acknowledgeRecovery(),
                    child: const Text('OK'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (outbox.pending > 0) {
      final n = outbox.pending;
      final attention = outbox.needAttention;
      final detail = outbox.syncing
          ? 'Sending…'
          : attention > 0
          ? '$attention ${attention == 1 ? 'needs' : 'need'} your attention.'
          : 'They will be sent automatically when you are back online.';
      cards.add(
        Card(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
            child: Row(
              children: [
                Icon(
                  attention > 0
                      ? Icons.error_outline
                      : Icons.cloud_upload_outlined,
                  color: attention > 0
                      ? theme.colorScheme.error
                      : theme.colorScheme.primary,
                  semanticLabel: '',
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '$n ${n == 1 ? 'entry is' : 'entries are'} waiting to be sent',
                        style: theme.textTheme.titleSmall,
                      ),
                      Text(detail, style: theme.textTheme.bodySmall),
                      Text(
                        'Balances do not include ${n == 1 ? 'it' : 'them'} yet.',
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                TextButton(
                  onPressed: () => context.push(Routes.outbox),
                  child: const Text('View'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (cards.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: cards,
    );
  }
}

String outboxEntryTitle(OutboxItem item, Map<String, String> names) {
  final text = item.description?.trim();
  if (item.kind == OutboxKind.transfer) {
    final to = names[item.toAccountId];
    return (text != null && text.isNotEmpty)
        ? text
        : (to == null ? 'Transfer' : 'Transfer to $to');
  }
  return (text != null && text.isNotEmpty)
      ? text
      : (item.type?.label ?? 'Transaction');
}

/// Entries waiting to be sent, shown at the top of an activity list so they are not invisible.
class PendingEntries extends StatelessWidget {
  const PendingEntries({
    super.key,
    required this.items,
    required this.names,
    this.accountId,
  });

  final List<OutboxItem> items;
  final Map<String, String> names;

  /// When viewing one account, the effect shown is on that account.
  final String? accountId;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Semantics(
            header: true,
            child: Text('Not sent yet', style: theme.textTheme.titleSmall),
          ),
        ),
        for (final item in items)
          ListTile(
            onTap: () => context.push(Routes.outbox),
            leading: CircleAvatar(
              backgroundColor: theme.colorScheme.tertiaryContainer,
              child: Icon(
                item.state == OutboxState.needsReview ||
                        item.state == OutboxState.failed
                    ? Icons.error_outline
                    : Icons.cloud_upload_outlined,
                color: theme.colorScheme.onTertiaryContainer,
                semanticLabel: '',
              ),
            ),
            title: Text(
              outboxEntryTitle(item, names),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              item.state == OutboxState.needsReview
                  ? 'Needs your attention'
                  : item.state == OutboxState.failed
                  ? 'Could not be sent'
                  : 'Waiting to be sent',
            ),
            trailing: SignedAmountText(
              item.displayEffectOn(accountId ?? item.accountId),
            ),
          ),
        const Divider(height: 1),
      ],
    );
  }
}
