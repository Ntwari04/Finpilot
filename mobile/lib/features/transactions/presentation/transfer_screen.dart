import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import '../../../core/errors/data_failure.dart';
import '../../../shared/money/money.dart';
import '../../../shared/validation/validators.dart';
import '../../../shared/widgets/entry_date.dart';
import '../../accounts/domain/account.dart';
import '../../accounts/presentation/accounts_providers.dart';
import '../../auth/presentation/auth_scaffold.dart';
import '../../outbox/presentation/outbox_providers.dart';
import '../../../shared/widgets/safe_padding.dart';
import 'transactions_providers.dart';

class TransferScreen extends ConsumerWidget {
  const TransferScreen({super.key, this.fromAccountId});

  final String? fromAccountId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accounts = ref.watch(accountsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Transfer between accounts')),
      body: accounts.when(
        loading: () => const Center(
          child: CircularProgressIndicator(semanticsLabel: 'Loading'),
        ),
        error: (_, _) => Center(
          child: FilledButton(
            onPressed: () => ref.invalidate(accountsProvider),
            child: const Text('Try again'),
          ),
        ),
        data: (list) => list.length < 2
            ? const Padding(
                padding: EdgeInsets.all(24),
                child: Center(
                  child: Text(
                    'You need at least two accounts to transfer between them.',
                  ),
                ),
              )
            : _TransferForm(accounts: list, fromAccountId: fromAccountId),
      ),
    );
  }
}

class _TransferForm extends ConsumerStatefulWidget {
  const _TransferForm({required this.accounts, this.fromAccountId});

  final List<Account> accounts;
  final String? fromAccountId;

  @override
  ConsumerState<_TransferForm> createState() => _TransferFormState();
}

class _TransferFormState extends ConsumerState<_TransferForm> {
  final _formKey = GlobalKey<FormState>();
  final _amount = TextEditingController();
  final _description = TextEditingController();
  String _operationId = const Uuid().v4();

  late String _fromId;
  late String _toId;
  DateTime _day = DateTime.now();
  bool _busy = false;
  String? _error;

  Account _account(String id) => widget.accounts.firstWhere((a) => a.id == id);

  @override
  void initState() {
    super.initState();
    final ids = widget.accounts.map((a) => a.id).toList();
    _fromId =
        (widget.fromAccountId != null && ids.contains(widget.fromAccountId))
        ? widget.fromAccountId!
        : ids.first;
    _toId = ids.firstWhere((id) => id != _fromId);
  }

  @override
  void dispose() {
    _amount.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !_formKey.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final messenger = ScaffoldMessenger.of(context);
      final outcome = await saveOrQueueTransfer(
        ref,
        operationId: _operationId,
        fromAccountId: _fromId,
        toAccountId: _toId,
        amount: Money.tryParse(_amount.text)!,
        date: entryTimestamp(_day),
        description: _description.text,
      );
      invalidateLedger(ref);
      if (outcome == SaveOutcome.queued) {
        messenger.showSnackBar(
          const SnackBar(content: Text(kSavedOfflineMessage)),
        );
      }
      if (mounted) context.pop();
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
    final entered = Money.tryParse(_amount.text);
    final from = _account(_fromId);
    // Overdrafts are allowed (and flagged), so this only informs; it never blocks.
    final overdraws =
        entered != null &&
        entered.amount > 0 &&
        entered.amount > from.balance.amount;

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24).plusBottomInset(context),
        child: Form(
          autovalidateMode: AutovalidateMode.onUserInteraction,
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: _fromId,
                decoration: InputDecoration(
                  labelText: 'From',
                  helperText: 'Balance ${from.balance.format()}',
                ),
                items: [
                  for (final a in widget.accounts)
                    DropdownMenuItem(value: a.id, child: Text(a.name)),
                ],
                onChanged: (id) => setState(() => _fromId = id ?? _fromId),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: _toId,
                decoration: const InputDecoration(labelText: 'To'),
                items: [
                  for (final a in widget.accounts)
                    DropdownMenuItem(value: a.id, child: Text(a.name)),
                ],
                validator: (id) =>
                    id == _fromId ? 'Choose a different account.' : null,
                onChanged: (id) => setState(() => _toId = id ?? _toId),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _amount,
                decoration: const InputDecoration(labelText: 'Amount (RWF)'),
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.next,
                validator: Validators.positiveAmount,
                onChanged: (_) => setState(() {}),
              ),
              if (overdraws)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    '${from.name} will be overdrawn by ${Money(entered.amount - from.balance.amount).format()}.',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _description,
                decoration: const InputDecoration(labelText: 'Note (optional)'),
                textCapitalization: TextCapitalization.sentences,
                validator: Validators.description,
              ),
              const SizedBox(height: 16),
              EntryDateField(
                date: _day,
                onChanged: (d) => setState(() => _day = d),
              ),
              const SizedBox(height: 24),
              if (_error != null) FormErrorText(_error!),
              FilledButton(
                onPressed: _busy ? null : _submit,
                child: _busy
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Transfer'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
