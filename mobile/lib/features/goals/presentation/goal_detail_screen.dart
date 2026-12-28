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
import '../../auth/presentation/auth_scaffold.dart';
import '../../profile/presentation/profile_providers.dart';
import '../domain/savings_goal.dart';
import 'goals_providers.dart';
import 'goals_screen.dart';
import '../../../shared/widgets/states.dart';
import '../../../shared/widgets/surfaces.dart';
import '../../../shared/widgets/safe_padding.dart';

/// One goal: progress, what to do with it, and its history.
class GoalDetailScreen extends ConsumerWidget {
  const GoalDetailScreen({super.key, required this.goalId});

  final String goalId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final overview = ref.watch(goalsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Savings goal')),
      body: overview.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => Center(
          child: FilledButton(
            onPressed: () => ref.invalidate(goalsProvider),
            child: const Text('Try again'),
          ),
        ),
        data: (o) {
          final goal = o.goals.where((g) => g.id == goalId).firstOrNull;
          if (goal == null) {
            return const Center(child: Text('That goal could not be found.'));
          }
          return _Detail(goal: goal);
        },
      ),
    );
  }
}

class _Detail extends ConsumerStatefulWidget {
  const _Detail({required this.goal});

  final SavingsGoal goal;

  @override
  ConsumerState<_Detail> createState() => _DetailState();
}

class _DetailState extends ConsumerState<_Detail> {
  bool _busy = false;

  Future<void> _archive(bool archived) async {
    setState(() => _busy = true);
    try {
      await ref
          .read(goalsRepositoryProvider)
          .setArchived(widget.goal.id, archived: archived);
      refreshGoals(ref);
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
    final g = widget.goal;
    final theme = Theme.of(context);
    final readOnly = ref.watch(readOnlyProvider);
    final off = _busy || readOnly;
    final history = ref.watch(goalContributionsProvider(g.id));

    return RefreshIndicator(
      onRefresh: () async {
        refreshGoals(ref);
        try {
          await ref.read(goalsProvider.future);
        } catch (_) {
          // The screen shows its own error state.
        }
      },
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16).plusBottomInset(context),
        children: [
          GoalCard(goal: g),
          const SizedBox(height: 4),
          if (g.isArchived)
            const Padding(
              padding: EdgeInsets.all(8),
              child: Text(
                'This goal is archived. Bring it back to add or take out money.',
              ),
            ),
          const SizedBox(height: 12),
          if (!g.isArchived) ...[
            FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
              onPressed: off
                  ? null
                  : () => showContributionDialog(
                      context,
                      ref,
                      g,
                      ContributionKind.contribution,
                    ),
              child: const Text('Set money aside'),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
              onPressed: (off || g.saved.amount == 0)
                  ? null
                  : () => showContributionDialog(
                      context,
                      ref,
                      g,
                      ContributionKind.withdrawal,
                    ),
              child: const Text('Take money out'),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
              onPressed: off ? null : () => context.push(Routes.goalEdit(g.id)),
              child: const Text('Edit goal'),
            ),
          ],
          const SizedBox(height: 8),
          TextButton(
            onPressed: off ? null : () => _archive(!g.isArchived),
            child: Text(g.isArchived ? 'Bring this goal back' : 'Archive goal'),
          ),
          const SizedBox(height: 8),
          Text(
            'Money set aside here is a plan. It does not move money between your accounts or change any balance; '
            'to actually move money, make a transfer.',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 16),
          Semantics(
            header: true,
            child: Text('History', style: theme.textTheme.titleMedium),
          ),
          history.when(
            loading: () => const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            ),
            error: (_, _) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  const Expanded(child: Text('History could not be loaded.')),
                  TextButton(
                    onPressed: () =>
                        ref.invalidate(goalContributionsProvider(g.id)),
                    child: const Text('Try again'),
                  ),
                ],
              ),
            ),
            data: (items) => items.isEmpty
                ? const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Text('Nothing has been set aside yet.'),
                  )
                : Column(
                    children: [for (final c in items) _HistoryTile(entry: c)],
                  ),
          ),
        ],
      ),
    );
  }
}

class _HistoryTile extends StatelessWidget {
  const _HistoryTile({required this.entry});

  final GoalContribution entry;

  @override
  Widget build(BuildContext context) {
    final out = entry.kind == ContributionKind.withdrawal;
    final lines = [
      DateFormat.yMMMd().format(entry.date),
      if (entry.note != null) entry.note!,
      if (entry.transactionId != null && entry.counts) 'Based on a transfer',
      if (!entry.counts)
        'No longer counts: the transfer it was based on was reversed',
    ];
    return TileCard(
      child: ListTile(
        leading: IconBubble(
          out ? Icons.remove_circle_outline : Icons.add_circle_outline,
          semanticLabel: out ? 'Taken out' : 'Set aside',
        ),
        title: Text(
          '${out ? '−' : '+'}${entry.amount.format()}',
          style: TextStyle(
            decoration: entry.counts ? null : TextDecoration.lineThrough,
          ),
        ),
        subtitle: Text(lines.join('\n')),
        isThreeLine: lines.length > 1,
      ),
    );
  }
}

/// Sets money aside for a goal, or takes it back out.
Future<void> showContributionDialog(
  BuildContext context,
  WidgetRef ref,
  SavingsGoal goal,
  ContributionKind kind,
) {
  return showDialog<void>(
    context: context,
    builder: (_) => _ContributionDialog(goal: goal, kind: kind),
  );
}

class _ContributionDialog extends ConsumerStatefulWidget {
  const _ContributionDialog({required this.goal, required this.kind});

  final SavingsGoal goal;
  final ContributionKind kind;

  @override
  ConsumerState<_ContributionDialog> createState() =>
      _ContributionDialogState();
}

class _ContributionDialogState extends ConsumerState<_ContributionDialog> {
  final _formKey = GlobalKey<FormState>();
  final _amount = TextEditingController();
  final _note = TextEditingController();

  /// One id per intent: kept when a save fails so a retry cannot record it twice.
  String _operationId = const Uuid().v4();
  String? _transactionId;
  DateTime _day = DateTime.now();
  bool _busy = false;
  String? _error;

  bool get _taking => widget.kind == ContributionKind.withdrawal;

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !_formKey.currentState!.validate()) return;
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(goalsRepositoryProvider)
          .addContribution(
            operationId: _operationId,
            goalId: widget.goal.id,
            kind: widget.kind,
            amount: Money.tryParse(_amount.text)!,
            date: DateTime(_day.year, _day.month, _day.day),
            note: _note.text,
            transactionId: _taking ? null : _transactionId,
          );
      refreshGoals(ref);
      navigator.pop();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            _taking ? 'Taken out of the goal.' : 'Set aside for the goal.',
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

  @override
  Widget build(BuildContext context) {
    final transfers = _taking
        ? const <LinkableTransfer>[]
        : (ref.watch(linkableTransfersProvider(widget.goal.id)).asData?.value ??
              const <LinkableTransfer>[]);
    final validTransfer = transfers.any(
      (t) => t.transactionId == _transactionId,
    );

    return AlertDialog(
      title: Text(_taking ? 'Take money out' : 'Set money aside'),
      content: SingleChildScrollView(
        child: Form(
          autovalidateMode: AutovalidateMode.onUserInteraction,
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _taking
                    ? '${widget.goal.name} has ${widget.goal.saved.format()} set aside. Taking money out here only '
                          'corrects the goal; it does not move money between accounts.'
                    : 'This records money you are setting aside for ${widget.goal.name}. It does not move money between accounts.',
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _amount,
                decoration: const InputDecoration(labelText: 'Amount (RWF)'),
                keyboardType: TextInputType.number,
                autofocus: true,
                validator: Validators.positiveAmount,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _note,
                decoration: const InputDecoration(labelText: 'Note (optional)'),
                validator: (v) => (v ?? '').length > 200
                    ? 'Use 200 characters or fewer.'
                    : null,
              ),
              const SizedBox(height: 12),
              EntryDateField(
                date: _day,
                onChanged: (d) => setState(() => _day = d),
              ),
              if (!_taking && transfers.isNotEmpty) ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<String?>(
                  initialValue: validTransfer ? _transactionId : null,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Based on a transfer (optional)',
                    helperText:
                        'Pick the transfer this money came from so it is not counted twice.',
                  ),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('Not based on a transfer'),
                    ),
                    for (final t in transfers)
                      DropdownMenuItem<String?>(
                        value: t.transactionId,
                        child: Text(
                          '${DateFormat.MMMd().format(t.date)} · ${t.accountName} · ${t.available.format()} free',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (id) => setState(() => _transactionId = id),
                ),
              ],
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
          onPressed: _busy ? null : _submit,
          child: const Text('Save'),
        ),
      ],
    );
  }
}
