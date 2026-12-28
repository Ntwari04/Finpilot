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
import '../../accounts/presentation/accounts_providers.dart';
import '../../auth/presentation/auth_scaffold.dart';
import '../../profile/presentation/profile_providers.dart';
import '../../transactions/presentation/transactions_providers.dart';
import '../domain/debt.dart';
import 'debts_providers.dart';
import 'debts_screen.dart';
import '../../../shared/widgets/states.dart';
import '../../../shared/widgets/surfaces.dart';
import '../../../shared/widgets/safe_padding.dart';

/// One debt: what is owed, what has been paid, and the payment history.
class DebtDetailScreen extends ConsumerWidget {
  const DebtDetailScreen({super.key, required this.debtId});

  final String debtId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final overview = ref.watch(debtsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Debt')),
      body: overview.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => Center(
          child: FilledButton(
            onPressed: () => ref.invalidate(debtsProvider),
            child: const Text('Try again'),
          ),
        ),
        data: (o) {
          final debt = o.debts.where((d) => d.id == debtId).firstOrNull;
          if (debt == null) {
            return const Center(child: Text('That debt could not be found.'));
          }
          return _Detail(debt: debt);
        },
      ),
    );
  }
}

class _Detail extends ConsumerStatefulWidget {
  const _Detail({required this.debt});

  final Debt debt;

  @override
  ConsumerState<_Detail> createState() => _DetailState();
}

class _DetailState extends ConsumerState<_Detail> {
  bool _busy = false;

  Future<void> _archive(bool archived) async {
    setState(() => _busy = true);
    try {
      await ref
          .read(debtsRepositoryProvider)
          .setArchived(widget.debt.id, archived: archived);
      refreshDebts(ref);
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
    final d = widget.debt;
    final theme = Theme.of(context);
    final readOnly = ref.watch(readOnlyProvider);
    final off = _busy || readOnly;
    final history = ref.watch(debtPaymentsProvider(d.id));

    return RefreshIndicator(
      onRefresh: () async {
        refreshDebts(ref);
        try {
          await ref.read(debtsProvider.future);
        } catch (_) {
          // The screen shows its own error state.
        }
      },
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16).plusBottomInset(context),
        children: [
          DebtCard(debt: d),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              'Paid so far: ${d.principalPaid.format()} off the debt, '
              '${d.interestPaid.format()} in interest, ${d.feesPaid.format()} in fees.',
            ),
          ),
          if (d.isArchived)
            const Padding(
              padding: EdgeInsets.all(8),
              child: Text(
                'This debt is archived. Bring it back to record payments.',
              ),
            ),
          const SizedBox(height: 12),
          if (!d.isArchived) ...[
            FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
              onPressed: off
                  ? null
                  : () => showDebtPaymentDialog(context, ref, d),
              child: const Text('Record payment'),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
              onPressed: off ? null : () => context.push(Routes.debtEdit(d.id)),
              child: const Text('Edit debt'),
            ),
          ],
          const SizedBox(height: 8),
          TextButton(
            onPressed: off ? null : () => _archive(!d.isArchived),
            child: Text(d.isArchived ? 'Bring this debt back' : 'Archive debt'),
          ),
          const SizedBox(height: 8),
          Text(
            'A payment is recorded as one expense in the account you pay from. Only the part that reduces the debt '
            'lowers what you owe; interest and fees are shown separately. Interest is not added automatically.',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 16),
          Semantics(
            header: true,
            child: Text('Payments', style: theme.textTheme.titleMedium),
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
                  const Expanded(child: Text('Payments could not be loaded.')),
                  TextButton(
                    onPressed: () => ref.invalidate(debtPaymentsProvider(d.id)),
                    child: const Text('Try again'),
                  ),
                ],
              ),
            ),
            data: (items) => items.isEmpty
                ? const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Text('No payments recorded yet.'),
                  )
                : Column(
                    children: [for (final p in items) _PaymentTile(payment: p)],
                  ),
          ),
        ],
      ),
    );
  }
}

class _PaymentTile extends StatelessWidget {
  const _PaymentTile({required this.payment});

  final DebtPayment payment;

  @override
  Widget build(BuildContext context) {
    final p = payment;
    final split = [
      if (p.principal.amount > 0) '${p.principal.format()} off the debt',
      if (p.interest.amount > 0) '${p.interest.format()} interest',
      if (p.fee.amount > 0) '${p.fee.format()} fees',
    ].join(', ');
    final lines = [
      DateFormat.yMMMd().format(p.date),
      split,
      if (p.note != null) p.note!,
      if (!p.counts) 'No longer counts: the payment was reversed',
    ];
    return TileCard(
      child: ListTile(
        leading: const IconBubble(
          Icons.payments_outlined,
          semanticLabel: 'Payment',
        ),
        title: Text(
          p.total.format(),
          style: TextStyle(
            decoration: p.counts ? null : TextDecoration.lineThrough,
          ),
        ),
        subtitle: Text(lines.join('\n')),
        isThreeLine: lines.length > 2,
      ),
    );
  }
}

/// Records a payment towards a debt.
Future<void> showDebtPaymentDialog(
  BuildContext context,
  WidgetRef ref,
  Debt debt,
) {
  return showDialog<void>(
    context: context,
    builder: (_) => _PaymentDialog(debt: debt),
  );
}

class _PaymentDialog extends ConsumerStatefulWidget {
  const _PaymentDialog({required this.debt});

  final Debt debt;

  @override
  ConsumerState<_PaymentDialog> createState() => _PaymentDialogState();
}

class _PaymentDialogState extends ConsumerState<_PaymentDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _principal = TextEditingController(
    text: '${_suggested().amount}',
  );
  final _interest = TextEditingController();
  final _fee = TextEditingController();
  final _note = TextEditingController();

  /// One id per intent: kept when a save fails so a retry cannot record the payment twice.
  String _operationId = const Uuid().v4();
  String? _accountId;
  DateTime _day = DateTime.now();
  bool _busy = false;
  String? _error;

  Money _suggested() {
    final d = widget.debt;
    final min = d.minimumPayment;
    if (min == null) return d.balance;
    return min.amount > d.balance.amount ? d.balance : min;
  }

  @override
  void dispose() {
    _principal.dispose();
    _interest.dispose();
    _fee.dispose();
    _note.dispose();
    super.dispose();
  }

  Money _part(TextEditingController c) => c.text.trim().isEmpty
      ? const Money(0)
      : (Money.tryParse(c.text) ?? const Money(0));

  String? _partError(String? v) {
    if ((v ?? '').trim().isEmpty) return null;
    return Money.tryParse(v!) == null
        ? 'Enter a whole amount in RWF, for example 5,000.'
        : null;
  }

  Future<void> _submit(String? account) async {
    if (_busy || !_formKey.currentState!.validate() || account == null) return;
    final principal = _part(_principal);
    final interest = _part(_interest);
    final fee = _part(_fee);
    if (principal.amount + interest.amount + fee.amount <= 0) {
      setState(() => _error = 'Enter an amount greater than zero.');
      return;
    }
    if (principal.amount > widget.debt.balance.amount) {
      setState(
        () => _error =
            'The part that reduces the debt is more than the ${widget.debt.balance.format()} still owed.',
      );
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(debtsRepositoryProvider)
          .recordPayment(
            operationId: _operationId,
            debtId: widget.debt.id,
            accountId: account,
            principal: principal,
            interest: interest,
            fee: fee,
            date: DateTime(_day.year, _day.month, _day.day),
            note: _note.text,
          );
      invalidateLedger(ref);
      refreshDebts(ref);
      navigator.pop();
      messenger.showSnackBar(
        const SnackBar(content: Text('Payment recorded.')),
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
    final accounts = ref.watch(accountsProvider).asData?.value ?? const [];
    final selected =
        (accounts.any((a) => a.id == _accountId) ? _accountId : null) ??
        (accounts.isEmpty ? null : accounts.first.id);
    final total = Money(
      _part(_principal).amount + _part(_interest).amount + _part(_fee).amount,
    );

    // Overdrafts are allowed and flagged, so this only informs; it never blocks.
    final source = accounts.where((a) => a.id == selected).firstOrNull;
    final overdrawnBy = source != null && total.amount > source.balance.amount
        ? Money(total.amount - source.balance.amount)
        : null;

    return AlertDialog(
      title: const Text('Record payment'),
      content: SingleChildScrollView(
        child: Form(
          autovalidateMode: AutovalidateMode.onUserInteraction,
          key: _formKey,
          onChanged: () => setState(() {}),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '${widget.debt.name}: ${widget.debt.balance.format()} still owed. '
                'Split what you paid into the part that reduces the debt and any interest or fees.',
              ),
              const SizedBox(height: 12),
              if (accounts.isEmpty)
                const Text('Add an account first to record this.')
              else
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: selected,
                  decoration: const InputDecoration(labelText: 'Paid from'),
                  items: [
                    for (final a in accounts)
                      DropdownMenuItem(value: a.id, child: Text(a.name)),
                  ],
                  onChanged: (id) => setState(() => _accountId = id),
                ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _principal,
                decoration: const InputDecoration(
                  labelText: 'Reduces the debt (RWF)',
                ),
                keyboardType: TextInputType.number,
                validator: _partError,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _interest,
                decoration: const InputDecoration(
                  labelText: 'Interest (RWF, optional)',
                ),
                keyboardType: TextInputType.number,
                validator: _partError,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _fee,
                decoration: const InputDecoration(
                  labelText: 'Fees (RWF, optional)',
                ),
                keyboardType: TextInputType.number,
                validator: _partError,
              ),
              const SizedBox(height: 8),
              Text(
                'Total paid: ${total.format()}',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              if (overdrawnBy != null) ...[
                const SizedBox(height: 4),
                Text(
                  '${source!.name} will be overdrawn by ${overdrawnBy.format()}.',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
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
          onPressed: _busy ? null : () => _submit(selected),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
