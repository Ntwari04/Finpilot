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
import '../domain/ledger.dart';
import '../../outbox/presentation/outbox_providers.dart';
import '../../../shared/widgets/safe_padding.dart';
import 'transactions_providers.dart';

class AddTransactionScreen extends ConsumerWidget {
  const AddTransactionScreen({super.key, this.initialAccountId});

  final String? initialAccountId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accounts = ref.watch(accountsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Add transaction')),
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
        data: (list) => list.isEmpty
            ? const Padding(
                padding: EdgeInsets.all(24),
                child: Center(
                  child: Text(
                    'Add an account first, then record transactions in it.',
                  ),
                ),
              )
            : _TransactionForm(
                accounts: list,
                initialAccountId: initialAccountId,
              ),
      ),
    );
  }
}

class _TransactionForm extends ConsumerStatefulWidget {
  const _TransactionForm({required this.accounts, this.initialAccountId});

  final List<Account> accounts;
  final String? initialAccountId;

  @override
  ConsumerState<_TransactionForm> createState() => _TransactionFormState();
}

class _TransactionFormState extends ConsumerState<_TransactionForm> {
  final _formKey = GlobalKey<FormState>();
  final _amount = TextEditingController();
  final _description = TextEditingController();

  /// One id per intent. It is kept when a save fails so that retrying cannot post twice, and replaced only
  /// when the server says this id was already used for different details.
  String _operationId = const Uuid().v4();

  late String _accountId;
  TransactionType _type = TransactionType.expense;
  String? _categoryId;
  DateTime _day = DateTime.now();
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final ids = widget.accounts.map((a) => a.id);
    _accountId =
        (widget.initialAccountId != null &&
            ids.contains(widget.initialAccountId))
        ? widget.initialAccountId!
        : widget.accounts.first.id;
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
      final outcome = await saveOrQueuePost(
        ref,
        operationId: _operationId,
        accountId: _accountId,
        amount: Money.tryParse(_amount.text)!,
        type: _type,
        date: entryTimestamp(_day),
        description: _description.text,
        categoryId: _categoryId,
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
    final categories =
        ref.watch(categoriesProvider).asData?.value ?? const <Category>[];
    final wanted = _type.usesIncomeCategories
        ? CategoryKind.income
        : CategoryKind.expense;
    final options = categories.where((c) => c.kind == wanted).toList();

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
                initialValue: _accountId,
                decoration: const InputDecoration(labelText: 'Account'),
                items: [
                  for (final a in widget.accounts)
                    DropdownMenuItem(value: a.id, child: Text(a.name)),
                ],
                onChanged: (id) =>
                    setState(() => _accountId = id ?? _accountId),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<TransactionType>(
                isExpanded: true,
                initialValue: _type,
                decoration: const InputDecoration(labelText: 'Type'),
                items: [
                  for (final t in TransactionType.postable)
                    DropdownMenuItem(value: t, child: Text(t.label)),
                ],
                onChanged: (t) => setState(() {
                  _type = t ?? _type;
                  _categoryId =
                      null; // categories differ between income and expense kinds
                }),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _amount,
                decoration: const InputDecoration(labelText: 'Amount (RWF)'),
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.next,
                validator: Validators.positiveAmount,
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _description,
                decoration: const InputDecoration(labelText: 'Note (optional)'),
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.next,
                validator: Validators.description,
              ),
              const SizedBox(height: 16),
              EntryDateField(
                date: _day,
                onChanged: (d) => setState(() => _day = d),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String?>(
                isExpanded: true,
                key: ValueKey('category-$wanted'),
                initialValue: _categoryId,
                decoration: const InputDecoration(
                  labelText: 'Category (optional)',
                ),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('No category'),
                  ),
                  for (final c in options)
                    DropdownMenuItem<String?>(value: c.id, child: Text(c.name)),
                ],
                onChanged: (id) => setState(() => _categoryId = id),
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
                    : const Text('Save transaction'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
