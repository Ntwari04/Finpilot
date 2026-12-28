import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../../../app/router_redirect.dart';
import '../../../core/errors/data_failure.dart';
import '../../../shared/money/money.dart';
import '../../../shared/validation/validators.dart';
import '../../../shared/widgets/entry_date.dart';
import '../../accounts/domain/account.dart';
import '../../accounts/presentation/accounts_providers.dart';
import '../../auth/presentation/auth_scaffold.dart';
import '../../profile/presentation/profile_providers.dart';
import '../../transactions/presentation/transactions_providers.dart';
import '../domain/recurring.dart';
import 'bills_providers.dart';
import '../../../shared/widgets/label_value_row.dart';
import '../../../app/design_tokens.dart';
import '../../../shared/widgets/finance_art.dart';
import '../../../shared/widgets/states.dart';
import '../../../shared/widgets/surfaces.dart';
import '../../../shared/widgets/safe_padding.dart';

/// Recurring bills and regular income: what is due, what is overdue, and the schedules behind them.
/// A schedule is only an expectation; nothing is posted until the person records a payment.
class BillsScreen extends ConsumerWidget {
  const BillsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final overview = ref.watch(recurringOverviewProvider);
    final readOnly = ref.watch(readOnlyProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Bills and regular income')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: readOnly ? null : () => context.push(Routes.billNew),
        icon: const Icon(Icons.add),
        label: const Text('Add schedule'),
      ),
      body: overview.when(
        loading: () => const Center(
          child: CircularProgressIndicator(semanticsLabel: 'Loading bills'),
        ),
        error: (_, _) => ErrorState(
          'Bills could not be loaded.',
          onRetry: () => ref.invalidate(recurringOverviewProvider),
        ),
        data: (o) => RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(recurringOverviewProvider);
            try {
              await ref.read(recurringOverviewProvider.future);
            } catch (_) {
              // The error state is shown by the screen itself.
            }
          },
          child: _Body(overview: o, readOnly: readOnly),
        ),
      ),
    );
  }
}

class _Body extends StatelessWidget {
  const _Body({required this.overview, required this.readOnly});

  final RecurringOverview overview;
  final bool readOnly;

  @override
  Widget build(BuildContext context) {
    final overdue = [
      for (final o in overview.occurrences)
        if (o.status == OccurrenceStatus.overdue) o,
    ];
    final coming = [
      for (final o in overview.occurrences)
        if (o.status == OccurrenceStatus.upcoming ||
            o.status == OccurrenceStatus.partial)
          o,
    ];
    final settled = [
      for (final o in overview.occurrences.reversed)
        if (o.status == OccurrenceStatus.paid ||
            o.status == OccurrenceStatus.skipped)
          o,
    ];
    final live = [
      for (final i in overview.items)
        if (!i.isCancelled) i,
    ];
    final cancelled = [
      for (final i in overview.items)
        if (i.isCancelled) i,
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
        if (overview.items.isEmpty)
          const EmptyState(
            art: FinanceArtKind.ledger,
            'No schedules yet. Add a bill or a regular income to see what is due and when. '
            'A schedule only reminds you of what to expect: nothing is recorded until you say it was paid.',
          ),
        if (overdue.isNotEmpty) ...[
          const SectionHeader('Overdue'),
          for (final o in overdue)
            _OccurrenceTile(occurrence: o, today: overview.today),
        ],
        if (coming.isNotEmpty) ...[
          const SectionHeader('Coming up'),
          for (final o in coming)
            _OccurrenceTile(occurrence: o, today: overview.today),
        ] else if (overview.items.isNotEmpty && overdue.isEmpty) ...[
          const SectionHeader('Coming up'),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text('Nothing is due in the next 60 days.'),
          ),
        ],
        if (live.isNotEmpty) ...[
          const SectionHeader('Schedules'),
          for (final i in live) _ItemTile(item: i, readOnly: readOnly),
        ],
        if (settled.isNotEmpty) ...[
          const SectionHeader('Paid or skipped'),
          for (final o in settled)
            _OccurrenceTile(occurrence: o, today: overview.today),
        ],
        if (cancelled.isNotEmpty) ...[
          const SectionHeader('Cancelled'),
          for (final i in cancelled) _ItemTile(item: i, readOnly: readOnly),
        ],
      ],
    );
  }
}

String _dueText(RecurringOccurrence o, DateTime today) {
  final date = DateFormat.MMMd().format(o.dueDate);
  if (o.status == OccurrenceStatus.overdue) {
    final days = today.difference(o.dueDate).inDays;
    return '$date, ${days == 1 ? '1 day' : '$days days'} overdue';
  }
  final days = o.dueDate.difference(today).inDays;
  if (o.status == OccurrenceStatus.upcoming ||
      o.status == OccurrenceStatus.partial) {
    if (days == 0) return 'Due today';
    if (days == 1) return 'Due tomorrow';
  }
  return 'Due $date';
}

class _OccurrenceTile extends ConsumerWidget {
  const _OccurrenceTile({required this.occurrence, required this.today});

  final RecurringOccurrence occurrence;
  final DateTime today;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final o = occurrence;
    final income = o.kind == RecurringKind.income;
    final paidWord = income ? 'received' : 'paid';
    final detail = switch (o.status) {
      OccurrenceStatus.partial || OccurrenceStatus.overdue
          when o.paid.amount > 0 =>
        '${o.paid.format()} $paidWord of ${o.expected.format()}',
      OccurrenceStatus.paid => '${o.paid.format()} $paidWord',
      _ => o.expected.format(),
    };
    return TileCard(
      child: ListTile(
        leading: IconBubble(
          income ? Icons.south_west : Icons.north_east,
          color: income ? AppColors.primary : AppColors.amber,
          semanticLabel: income ? 'Income' : 'Bill',
        ),
        title: Text(o.name),
        subtitle: Text('${_dueText(o, today)}\n$detail'),
        isThreeLine: true,
        trailing: StatusPill(
          o.status.label,
          color: switch (o.status) {
            OccurrenceStatus.overdue => AppColors.error,
            OccurrenceStatus.paid => AppColors.primary,
            OccurrenceStatus.skipped => AppColors.textMuted,
            _ => AppColors.amber,
          },
        ),
        onTap: () => showOccurrenceSheet(context, ref, o),
      ),
    );
  }
}

class _ItemTile extends ConsumerWidget {
  const _ItemTile({required this.item, required this.readOnly});

  final RecurringItem item;
  final bool readOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final next = item.nextDue == null
        ? null
        : 'next ${DateFormat.MMMd().format(item.nextDue!)}';
    final parts = [
      item.frequency.label,
      if (item.isActive && next != null) next,
      if (!item.isActive) item.status.label,
    ];
    final income = item.kind == RecurringKind.income;
    return TileCard(
      child: ListTile(
        leading: IconBubble(
          income ? Icons.south_west : Icons.north_east,
          color: income ? AppColors.primary : AppColors.amber,
          semanticLabel: item.kind.label,
        ),
        title: Text(item.name),
        subtitle: Text(parts.join(' · ')),
        trailing: Text(
          item.amount.format(),
          style: Theme.of(context).textTheme.titleSmall,
        ),
        onTap: () => context.push(Routes.billEdit(item.id)),
      ),
    );
  }
}

/// Details of one due date, with what can be done to it.
Future<void> showOccurrenceSheet(
  BuildContext context,
  WidgetRef ref,
  RecurringOccurrence o,
) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => _OccurrenceSheet(occurrence: o),
  );
}

class _OccurrenceSheet extends ConsumerStatefulWidget {
  const _OccurrenceSheet({required this.occurrence});

  final RecurringOccurrence occurrence;

  @override
  ConsumerState<_OccurrenceSheet> createState() => _OccurrenceSheetState();
}

class _OccurrenceSheetState extends ConsumerState<_OccurrenceSheet> {
  bool _busy = false;

  Future<void> _skip(bool skip) async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    setState(() => _busy = true);
    try {
      await ref
          .read(recurringRepositoryProvider)
          .setSkipped(widget.occurrence.id, skipped: skip);
      refreshRecurring(ref);
      navigator.pop();
      messenger.showSnackBar(
        SnackBar(
          content: Text(skip ? 'Skipped this one.' : 'Brought back this one.'),
        ),
      );
    } on DataFailure catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final o = widget.occurrence;
    final theme = Theme.of(context);
    final readOnly = ref.watch(readOnlyProvider);
    final income = o.kind == RecurringKind.income;
    final off = _busy || readOnly;

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(o.name, style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            _Row('Due', DateFormat.yMMMd().format(o.dueDate)),
            _Row('Expected', o.expected.format()),
            _Row(income ? 'Received so far' : 'Paid so far', o.paid.format()),
            if (o.status != OccurrenceStatus.skipped)
              _Row(
                income ? 'Still to receive' : 'Still to pay',
                o.remaining.format(),
              ),
            _Row('Status', o.status.label),
            const SizedBox(height: 16),
            if (o.canRecordPayment)
              FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
                onPressed: off
                    ? null
                    : () async {
                        final navigator = Navigator.of(context);
                        await showRecordPaymentDialog(context, ref, o);
                        if (navigator.mounted) navigator.pop();
                      },
                child: Text(
                  income ? 'Record money received' : 'Record payment',
                ),
              ),
            if (o.canSkip) ...[
              const SizedBox(height: 8),
              OutlinedButton(
                style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
                onPressed: off ? null : () => _skip(true),
                child: const Text('Skip this one'),
              ),
            ],
            if (o.canReopen) ...[
              const SizedBox(height: 8),
              OutlinedButton(
                style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
                onPressed: off ? null : () => _skip(false),
                child: const Text('Bring it back'),
              ),
            ],
            if (o.paid.amount > 0)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: Text(
                  'To undo a payment, reverse that entry in Activity. It then stops counting here.',
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: LabelValueRow(children: [Text(label), Text(value)]),
  );
}

/// Records a payment (or money received) towards a due date. It becomes an ordinary entry in Activity, in the
/// bill's category, and changes the account's balance like any other entry.
Future<void> showRecordPaymentDialog(
  BuildContext context,
  WidgetRef ref,
  RecurringOccurrence o,
) {
  return showDialog<void>(
    context: context,
    builder: (_) => _PaymentDialog(occurrence: o),
  );
}

class _PaymentDialog extends ConsumerStatefulWidget {
  const _PaymentDialog({required this.occurrence});

  final RecurringOccurrence occurrence;

  @override
  ConsumerState<_PaymentDialog> createState() => _PaymentDialogState();
}

class _PaymentDialogState extends ConsumerState<_PaymentDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _amount = TextEditingController(
    text:
        '${(widget.occurrence.remaining.amount > 0 ? widget.occurrence.remaining : widget.occurrence.expected).amount}',
  );
  final _note = TextEditingController();

  /// One id per intent: kept when a save fails so a retry cannot record the payment twice.
  String _operationId = const Uuid().v4();
  String? _accountId;
  DateTime _day = DateTime.now();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _submit(List<Account> accounts) async {
    if (_busy || !_formKey.currentState!.validate()) return;
    final account = _accountId ?? _defaultAccount(accounts);
    if (account == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(recurringRepositoryProvider)
          .recordPayment(
            operationId: _operationId,
            occurrenceId: widget.occurrence.id,
            accountId: account,
            amount: Money.tryParse(_amount.text)!,
            date: entryTimestamp(_day),
            description: _note.text,
          );
      invalidateLedger(ref);
      refreshRecurring(ref);
      navigator.pop();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            widget.occurrence.kind == RecurringKind.income
                ? 'Money received recorded.'
                : 'Payment recorded.',
          ),
        ),
      );
    } on DataFailure catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        if (e.code == DataFailureCode.idempotencyReused) {
          _operationId = const Uuid().v4();
        }
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String? _defaultAccount(List<Account> accounts) {
    if (accounts.isEmpty) return null;
    final item = ref
        .read(recurringOverviewProvider)
        .asData
        ?.value
        .items
        .where((i) => i.id == widget.occurrence.itemId)
        .firstOrNull;
    final preferred = item?.accountId;
    if (preferred != null && accounts.any((a) => a.id == preferred)) {
      return preferred;
    }
    return accounts.first.id;
  }

  @override
  Widget build(BuildContext context) {
    final accounts = ref.watch(accountsProvider).asData?.value ?? const [];
    final income = widget.occurrence.kind == RecurringKind.income;
    final selected = _accountId ?? _defaultAccount(accounts);

    return AlertDialog(
      title: Text(income ? 'Record money received' : 'Record payment'),
      content: SingleChildScrollView(
        child: Form(
          autovalidateMode: AutovalidateMode.onUserInteraction,
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '${widget.occurrence.name}, due ${DateFormat.yMMMd().format(widget.occurrence.dueDate)}. '
                'Expected ${widget.occurrence.expected.format()}'
                '${widget.occurrence.paid.amount > 0 ? ', ${widget.occurrence.paid.format()} already ${income ? 'received' : 'paid'}' : ''}. '
                'You can enter a smaller amount and record the rest later.',
              ),
              const SizedBox(height: 12),
              if (accounts.isEmpty)
                const Text('Add an account first to record this.')
              else
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: selected,
                  decoration: InputDecoration(
                    labelText: income ? 'Received into' : 'Paid from',
                  ),
                  items: [
                    for (final a in accounts)
                      DropdownMenuItem(value: a.id, child: Text(a.name)),
                  ],
                  onChanged: (id) => setState(() => _accountId = id),
                ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _amount,
                decoration: const InputDecoration(labelText: 'Amount (RWF)'),
                keyboardType: TextInputType.number,
                validator: Validators.positiveAmount,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _note,
                decoration: const InputDecoration(labelText: 'Note (optional)'),
                validator: Validators.description,
              ),
              const SizedBox(height: 12),
              EntryDateField(
                date: _day,
                onChanged: (d) => setState(() => _day = d),
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                FormErrorText(_error!),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
          onPressed: (_busy || accounts.isEmpty)
              ? null
              : () => _submit(accounts),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
