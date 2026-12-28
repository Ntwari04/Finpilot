import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/errors/data_failure.dart';
import '../../../shared/money/money.dart';
import '../../../shared/validation/validators.dart';
import '../../auth/presentation/auth_scaffold.dart';
import '../../profile/presentation/profile_providers.dart';
import '../domain/debt.dart';
import '../../../shared/widgets/safe_padding.dart';
import 'debts_providers.dart';

/// Adds a debt, or edits the one named by [debtId].
class DebtFormScreen extends ConsumerWidget {
  const DebtFormScreen({super.key, this.debtId});

  final String? debtId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final overview = ref.watch(debtsProvider);
    final editing = debtId != null;

    return Scaffold(
      appBar: AppBar(title: Text(editing ? 'Edit debt' : 'Add debt')),
      body: overview.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => Center(
          child: FilledButton(
            onPressed: () => ref.invalidate(debtsProvider),
            child: const Text('Try again'),
          ),
        ),
        data: (o) {
          final debt = editing
              ? o.debts.where((d) => d.id == debtId).firstOrNull
              : null;
          if (editing && debt == null) {
            return const Center(child: Text('That debt could not be found.'));
          }
          return _Form(debt: debt);
        },
      ),
    );
  }
}

class _Form extends ConsumerStatefulWidget {
  const _Form({required this.debt});

  final Debt? debt;

  @override
  ConsumerState<_Form> createState() => _FormState();
}

class _FormState extends ConsumerState<_Form> {
  final _formKey = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.debt?.name ?? '');
  late final _creditor = TextEditingController(
    text: widget.debt?.creditor ?? '',
  );
  late final _balance = TextEditingController(
    text: widget.debt == null ? '' : '${widget.debt!.startingBalance.amount}',
  );
  late final _minimum = TextEditingController(
    text: widget.debt?.minimumPayment == null
        ? ''
        : '${widget.debt!.minimumPayment!.amount}',
  );
  late final _dueDay = TextEditingController(
    text: widget.debt?.dueDay == null ? '' : '${widget.debt!.dueDay}',
  );
  bool _busy = false;
  String? _error;

  bool get _editing => widget.debt != null;

  @override
  void dispose() {
    _name.dispose();
    _creditor.dispose();
    _balance.dispose();
    _minimum.dispose();
    _dueDay.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || !_formKey.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final repo = ref.read(debtsRepositoryProvider);
    final minimum = _minimum.text.trim().isEmpty
        ? null
        : Money.tryParse(_minimum.text);
    final day = _dueDay.text.trim().isEmpty
        ? null
        : int.parse(_dueDay.text.trim());
    try {
      if (_editing) {
        await repo.update(
          id: widget.debt!.id,
          name: _name.text.trim(),
          creditor: _creditor.text,
          startingBalance: Money.tryParse(_balance.text)!,
          minimumPayment: minimum,
          dueDay: day,
        );
      } else {
        await repo.create(
          name: _name.text.trim(),
          creditor: _creditor.text,
          startingBalance: Money.tryParse(_balance.text)!,
          minimumPayment: minimum,
          dueDay: day,
        );
      }
      refreshDebts(ref);
      if (mounted) context.pop();
    } on DataFailure catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final readOnly = ref.watch(readOnlyProvider);
    final locked = _busy || readOnly;

    return SafeArea(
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
                enabled: !locked,
                decoration: const InputDecoration(
                  labelText: 'What is the debt?',
                ),
                textCapitalization: TextCapitalization.sentences,
                validator: (v) {
                  final t = v?.trim() ?? '';
                  if (t.isEmpty) return 'Enter a name for the debt.';
                  if (t.length > 80) return 'Use 80 characters or fewer.';
                  return null;
                },
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _creditor,
                enabled: !locked,
                decoration: const InputDecoration(
                  labelText: 'Who is it owed to? (optional)',
                ),
                textCapitalization: TextCapitalization.words,
                validator: (v) => (v?.trim().length ?? 0) > 80
                    ? 'Use 80 characters or fewer.'
                    : null,
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _balance,
                enabled: !locked,
                decoration: InputDecoration(
                  labelText: _editing
                      ? 'Starting balance (RWF)'
                      : 'Amount owed now (RWF)',
                  helperText: _editing
                      ? 'The amount owed when you started tracking. Payments already recorded are kept.'
                      : null,
                ),
                keyboardType: TextInputType.number,
                validator: Validators.positiveAmount,
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _minimum,
                enabled: !locked,
                decoration: const InputDecoration(
                  labelText: 'Minimum payment (RWF, optional)',
                ),
                keyboardType: TextInputType.number,
                validator: (v) => (v ?? '').trim().isEmpty
                    ? null
                    : Validators.positiveAmount(v),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _dueDay,
                enabled: !locked,
                decoration: const InputDecoration(
                  labelText: 'Day of the month it is due (optional)',
                  helperText:
                      'A 31 falls on the last day of months that are shorter.',
                ),
                keyboardType: TextInputType.number,
                validator: (v) {
                  final t = v?.trim() ?? '';
                  if (t.isEmpty) return null;
                  final n = int.tryParse(t);
                  if (n == null || n < 1 || n > 31) {
                    return 'Enter a day from 1 to 31.';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 24),
              if (_error != null) FormErrorText(_error!),
              FilledButton(
                onPressed: locked ? null : _save,
                child: _busy
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(_editing ? 'Save changes' : 'Add debt'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
