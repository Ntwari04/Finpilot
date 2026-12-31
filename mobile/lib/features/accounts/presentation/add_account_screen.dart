import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/errors/data_failure.dart';
import '../../../shared/money/money.dart';
import '../../../shared/validation/validators.dart';
import '../../auth/presentation/auth_scaffold.dart';
import '../domain/account.dart';
import '../../../shared/widgets/safe_padding.dart';
import 'accounts_providers.dart';

/// Adds an account, or edits one when [account] is given.
class AddAccountScreen extends ConsumerStatefulWidget {
  const AddAccountScreen({super.key, this.account});

  final Account? account;

  @override
  ConsumerState<AddAccountScreen> createState() => _AddAccountScreenState();
}

class _AddAccountScreenState extends ConsumerState<AddAccountScreen> {
  final _formKey = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.account?.name);
  late final _provider = TextEditingController(text: widget.account?.provider);
  final _opening = TextEditingController();
  late final _limit = TextEditingController(
    text: widget.account?.creditLimit?.amount.toString(),
  );
  late final _dueDay = TextEditingController(
    text: widget.account?.dueDay?.toString(),
  );
  late AccountType _type = widget.account?.type ?? AccountType.bank;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _provider.dispose();
    _opening.dispose();
    _limit.dispose();
    _dueDay.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !_formKey.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final repository = ref.read(accountsRepositoryProvider);
      final card = _type == AccountType.creditCard;
      final limit = card ? Money.tryParse(_limit.text) : null;
      final dueDay = card ? int.tryParse(_dueDay.text.trim()) : null;
      final editing = widget.account;
      if (editing == null) {
        final entered = Money.tryParse(_opening.text) ?? Money.zero;
        await repository.create(
          name: _name.text,
          type: _type,
          provider: _provider.text,
          // What is owed on a card is held as a balance below zero.
          openingBalance: card ? -entered : entered,
          creditLimit: limit,
          dueDay: dueDay,
        );
      } else {
        await repository.update(
          accountId: editing.id,
          name: _name.text,
          type: _type,
          provider: _provider.text,
          creditLimit: limit,
          dueDay: dueDay,
        );
      }
      ref.invalidate(accountsProvider);
      if (mounted) context.pop();
    } on DataFailure catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.account != null;
    final card = _type == AccountType.creditCard;
    return Scaffold(
      appBar: AppBar(title: Text(editing ? 'Edit account' : 'Add account')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24).plusBottomInset(context),
          child: Form(
            autovalidateMode: AutovalidateMode.onUserInteraction,
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextFormField(
                  controller: _name,
                  decoration: const InputDecoration(labelText: 'Account name'),
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.next,
                  validator: Validators.accountName,
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<AccountType>(
                  isExpanded: true,
                  initialValue: _type,
                  decoration: const InputDecoration(labelText: 'Type'),
                  items: [
                    for (final t in AccountType.values)
                      DropdownMenuItem(value: t, child: Text(t.label)),
                  ],
                  onChanged: (t) => setState(() => _type = t ?? _type),
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _provider,
                  decoration: const InputDecoration(
                    labelText: 'Provider (optional)',
                    helperText: 'For example the bank or mobile-money company',
                  ),
                  textInputAction: TextInputAction.next,
                ),
                if (!editing) ...[
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _opening,
                    decoration: InputDecoration(
                      labelText: card
                          ? 'Amount you owe today (RWF)'
                          : 'Current balance (RWF)',
                      helperText: card
                          ? 'Leave empty if you owe nothing. It is fixed once saved.'
                          : 'What the account holds today. It is fixed once saved.',
                    ),
                    keyboardType: TextInputType.number,
                    textInputAction: TextInputAction.next,
                    validator: Validators.openingBalance,
                  ),
                ],
                if (card) ...[
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _limit,
                    decoration: const InputDecoration(
                      labelText: 'Credit limit (optional)',
                    ),
                    keyboardType: TextInputType.number,
                    textInputAction: TextInputAction.next,
                    validator: Validators.creditLimit,
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _dueDay,
                    decoration: const InputDecoration(
                      labelText: 'Payment day of month (optional)',
                      helperText: 'You get a reminder before it, 1 to 31',
                    ),
                    keyboardType: TextInputType.number,
                    textInputAction: TextInputAction.done,
                    validator: Validators.dayOfMonth,
                  ),
                ],
                if (editing) ...[
                  const SizedBox(height: 16),
                  const Text(
                    'Editing does not change the balance. To correct it, use Check balance on the account.',
                  ),
                ],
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
                      : Text(editing ? 'Save changes' : 'Save account'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Loads the account being edited, then shows the form filled in.
class EditAccountScreen extends ConsumerWidget {
  const EditAccountScreen({super.key, required this.accountId});

  final String accountId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accounts = ref.watch(accountsProvider);
    final account = accounts.asData?.value
        .where((a) => a.id == accountId)
        .firstOrNull;
    if (account != null) return AddAccountScreen(account: account);
    return Scaffold(
      appBar: AppBar(),
      body: Center(
        child: accounts.isLoading
            ? const CircularProgressIndicator(semanticsLabel: 'Loading')
            : const Text('This account could not be found.'),
      ),
    );
  }
}
