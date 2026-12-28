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

class AddAccountScreen extends ConsumerStatefulWidget {
  const AddAccountScreen({super.key});

  @override
  ConsumerState<AddAccountScreen> createState() => _AddAccountScreenState();
}

class _AddAccountScreenState extends ConsumerState<AddAccountScreen> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _provider = TextEditingController();
  final _opening = TextEditingController();
  AccountType _type = AccountType.bank;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _provider.dispose();
    _opening.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !_formKey.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(accountsRepositoryProvider)
          .create(
            name: _name.text,
            type: _type,
            provider: _provider.text,
            openingBalance: Money.tryParse(_opening.text) ?? Money.zero,
          );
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
    return Scaffold(
      appBar: AppBar(title: const Text('Add account')),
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
                const SizedBox(height: 16),
                TextFormField(
                  controller: _opening,
                  decoration: const InputDecoration(
                    labelText: 'Current balance (RWF)',
                    helperText:
                        'What the account holds today. It is fixed once saved.',
                  ),
                  keyboardType: TextInputType.number,
                  textInputAction: TextInputAction.done,
                  validator: Validators.openingBalance,
                  onFieldSubmitted: (_) => _submit(),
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
                      : const Text('Save account'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
