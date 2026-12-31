import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../../../core/errors/data_failure.dart';
import '../../accounts/domain/account.dart';
import '../../accounts/presentation/accounts_providers.dart';
import '../../budgets/presentation/plan_tab.dart' show refreshBudgets;
import '../../profile/presentation/profile_providers.dart';
import '../../reports/presentation/reports_providers.dart';
import '../../transactions/presentation/transactions_providers.dart';
import '../domain/detected_transaction.dart';
import '../../../shared/widgets/safe_padding.dart';
import 'detections_providers.dart';

/// Mobile-money transactions noticed on the phone, waiting for the person (pending only).
/// Nothing here is in any balance, budget or report. Adding one creates an ordinary entry in the account the person
/// picks; dismissing changes nothing.
class DetectionsScreen extends ConsumerStatefulWidget {
  const DetectionsScreen({super.key});

  @override
  ConsumerState<DetectionsScreen> createState() => _DetectionsScreenState();
}

class _DetectionsScreenState extends ConsumerState<DetectionsScreen> {
  DetectionStatus _status = DetectionStatus.pending;
  bool _busy = false;
  // One operation id per item, so a repeated tap or retry can never add the same item twice.
  final Map<String, String> _operations = {};

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  void _refresh() {
    for (final s in DetectionStatus.values) {
      ref.invalidate(detectedProvider(s));
    }
  }

  Future<void> _add(DetectedTransaction item) async {
    // Ask again every time: a list that failed earlier (for example offline) must not stay failed.
    ref.invalidate(accountsProvider);
    final List<Account> accounts;
    try {
      accounts = await ref.read(accountsProvider.future);
    } catch (_) {
      _say(
        'Your accounts could not be loaded. Check your connection and try again.',
      );
      return;
    }
    if (!mounted) return;
    if (accounts.isEmpty) {
      _say('Add an account first.');
      return;
    }
    // The account this sender usually belongs to comes first.
    final suggested = item.source?.accountType;
    final ordered = [
      ...accounts.where((a) => a.type == suggested),
      ...accounts.where((a) => a.type != suggested),
    ];
    final account = await showDialog<Account>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(
          item.isIncoming
              ? 'Which account received it?'
              : 'Which account paid it?',
        ),
        children: [
          for (final a in ordered)
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(a),
              child: Text(
                a.type == suggested ? '${a.name} (suggested)' : a.name,
              ),
            ),
        ],
      ),
    );
    if (account == null) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(detectionsRepositoryProvider)
          .confirm(
            id: item.id,
            operationId: _operations.putIfAbsent(
              item.id,
              () => const Uuid().v4(),
            ),
            accountId: account.id,
          );
      _refresh();
      invalidateLedger(ref);
      refreshBudgets(ref);
      ref.invalidate(monthReportProvider);
      _say('Added to ${account.name}.');
    } on DataFailure catch (e) {
      _say(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _dismiss(DetectedTransaction item) async {
    setState(() => _busy = true);
    try {
      await ref.read(detectionsRepositoryProvider).dismiss(item.id);
      _refresh();
      _say('Dismissed. Nothing was changed.');
    } on DataFailure catch (e) {
      _say(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final readOnly = ref.watch(readOnlyProvider);
    final list = ref.watch(detectedProvider(_status));
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Detected transactions')),
      body: RefreshIndicator(
        onRefresh: () async {
          _refresh();
          try {
            await ref.read(detectedProvider(_status).future);
          } catch (_) {
            // The error state is shown by the screen itself.
          }
        },
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(
            16,
            8,
            16,
            32,
          ).plusBottomInset(context),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Waiting for you', style: theme.textTheme.titleMedium),
                    const SizedBox(height: 4),
                    const Text(
                      'These were read from your money messages. They are not in your balances, budgets or reports until you add them. '
                      'The message itself is never stored.',
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            SegmentedButton<DetectionStatus>(
              segments: const [
                ButtonSegment(
                  value: DetectionStatus.pending,
                  label: Text('Waiting'),
                ),
                ButtonSegment(
                  value: DetectionStatus.confirmed,
                  label: Text('Added'),
                ),
                ButtonSegment(
                  value: DetectionStatus.dismissed,
                  label: Text('Dismissed'),
                ),
              ],
              selected: {_status},
              onSelectionChanged: (v) => setState(() => _status = v.first),
            ),
            const SizedBox(height: 12),
            list.when(
              loading: () => const Center(
                child: CircularProgressIndicator(
                  semanticsLabel: 'Loading detected transactions',
                ),
              ),
              error: (_, _) => Column(
                children: [
                  const Text('Detected transactions could not be loaded.'),
                  TextButton(
                    onPressed: () => ref.invalidate(detectedProvider),
                    child: const Text('Try again'),
                  ),
                ],
              ),
              data: (items) {
                if (items.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Text(switch (_status) {
                      DetectionStatus.pending =>
                        'Nothing is waiting. Transactions read from your messages will appear here.',
                      DetectionStatus.confirmed => 'Nothing added yet.',
                      _ => 'Nothing dismissed.',
                    }),
                  );
                }
                return Column(
                  children: [
                    for (final item in items)
                      _DetectedCard(
                        item: item,
                        disabled: _busy || readOnly,
                        onAdd: () => _add(item),
                        onDismiss: () => _dismiss(item),
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _DetectedCard extends StatelessWidget {
  const _DetectedCard({
    required this.item,
    required this.disabled,
    required this.onAdd,
    required this.onDismiss,
  });

  final DetectedTransaction item;
  final bool disabled;
  final VoidCallback onAdd;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = (item.counterparty ?? '').trim().isEmpty
        ? 'Mobile money'
        : item.counterparty!.trim();
    final direction = item.isIncoming ? 'Money in' : 'Money out';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(label, style: theme.textTheme.titleMedium),
                ),
                Text(item.amount.format()),
              ],
            ),
            Text(
              [
                direction,
                if (item.source != null) item.source!.label,
                DateFormat.MMMd().format(item.detectedAt),
              ].join(', '),
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            switch (item.status) {
              DetectionStatus.pending => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Not in your balance yet.',
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      FilledButton(
                        onPressed: disabled ? null : onAdd,
                        child: const Text('Add as entry'),
                      ),
                      TextButton(
                        onPressed: disabled ? null : onDismiss,
                        child: const Text('Dismiss'),
                      ),
                    ],
                  ),
                ],
              ),
              DetectionStatus.confirmed => Text(
                item.autoAdded
                    ? 'Added automatically. If it is wrong, reverse it in Activity.'
                    : 'Added as an entry.',
              ),
              DetectionStatus.dismissed => const Text(
                'You dismissed this. Nothing was changed.',
              ),
            },
          ],
        ),
      ),
    );
  }
}
