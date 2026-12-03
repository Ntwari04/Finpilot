import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../../../core/errors/data_failure.dart';
import '../../../shared/validation/validators.dart';
import '../../../shared/widgets/amount_text.dart';
import '../../profile/presentation/profile_providers.dart';
import '../domain/ledger.dart';
import 'entry_tile.dart';
import 'transactions_providers.dart';

/// Details of one entry, with the option to reverse it. Posted history is never edited or deleted: a
/// reversal adds a new, linked entry that cancels the original's effect.
Future<void> showEntrySheet(
  BuildContext context, {
  required LedgerEntry entry,
  required Map<String, String> accountNames,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _EntrySheet(entry: entry, accountNames: accountNames),
  );
}

class _EntrySheet extends ConsumerStatefulWidget {
  const _EntrySheet({required this.entry, required this.accountNames});

  final LedgerEntry entry;
  final Map<String, String> accountNames;

  @override
  ConsumerState<_EntrySheet> createState() => _EntrySheetState();
}

class _EntrySheetState extends ConsumerState<_EntrySheet> {
  bool _busy = false;

  Future<void> _reverse({required bool wholeTransfer}) async {
    final reason = await showDialog<String>(
      context: context,
      builder: (_) => _ReasonDialog(wholeTransfer: wholeTransfer),
    );
    if (reason == null || !mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    setState(() => _busy = true);
    try {
      // A fresh id per confirmed reversal. If this one is repeated the server answers "already reversed".
      final repo = ref.read(transactionsRepositoryProvider);
      if (wholeTransfer) {
        await repo.reverseTransfer(
          operationId: const Uuid().v4(),
          transferId: widget.entry.transferId!,
          reason: reason,
        );
      } else {
        await repo.reverse(
          operationId: const Uuid().v4(),
          transactionId: widget.entry.id,
          reason: reason,
        );
      }
      invalidateLedger(ref);
      navigator.pop();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            wholeTransfer ? 'Transfer reversed.' : 'Entry reversed.',
          ),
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

  Future<void> _changeCategory(List<Category> categories) async {
    final entry = widget.entry;
    final wanted = entry.type.usesIncomeCategories
        ? CategoryKind.income
        : CategoryKind.expense;
    final choice = await showDialog<({String? id})>(
      context: context,
      builder: (_) => _CategoryDialog(
        categories: [
          for (final c in categories)
            if (c.kind == wanted) c,
        ],
        currentId: entry.categoryId,
      ),
    );
    if (choice == null || !mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    setState(() => _busy = true);
    try {
      await ref
          .read(transactionsRepositoryProvider)
          .setCategory(transactionId: entry.id, categoryId: choice.id);
      invalidateLedger(ref);
      navigator.pop();
      messenger.showSnackBar(
        const SnackBar(content: Text('Category updated.')),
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
    final entry = widget.entry;
    final theme = Theme.of(context);
    final readOnly = ref.watch(readOnlyProvider);
    final accountName = widget.accountNames[entry.accountId];
    final categories =
        ref.watch(categoriesProvider).asData?.value ?? const <Category>[];
    final categorisable = TransactionType.postable.contains(entry.type);

    String? note;
    if (entry.isReversed) {
      note = 'This entry has been reversed.';
    } else if (entry.type == TransactionType.reversal) {
      note = 'This entry cancels an earlier one.';
    }

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          24,
          0,
          24,
          24 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              entryTitle(entry, widget.accountNames),
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 4),
            SignedAmountText(
              entry.signedAmount,
              style: theme.textTheme.headlineSmall,
            ),
            const SizedBox(height: 16),
            _Detail('Type', entry.type.label),
            if (accountName != null) _Detail('Account', accountName),
            _Detail('Date', DateFormat.yMMMd().add_jm().format(entry.date)),
            if (categorisable)
              _Detail(
                'Category',
                categories
                        .where((c) => c.id == entry.categoryId)
                        .map((c) => c.name)
                        .firstOrNull ??
                    'None',
              ),
            if ((entry.description ?? '').trim().isNotEmpty)
              _Detail('Note', entry.description!.trim()),
            if (note != null) ...[
              const SizedBox(height: 8),
              Text(note, style: theme.textTheme.bodySmall),
            ],
            if (categorisable) ...[
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: (_busy || readOnly)
                    ? null
                    : () => _changeCategory(categories),
                icon: const Icon(Icons.label_outline),
                label: const Text('Change category'),
              ),
            ],
            if (entry.canReverse || entry.canReverseTransfer) ...[
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: (_busy || readOnly)
                    ? null
                    : () => _reverse(wholeTransfer: entry.canReverseTransfer),
                icon: const Icon(Icons.history),
                label: Text(
                  entry.canReverseTransfer
                      ? 'Reverse this transfer'
                      : 'Reverse this entry',
                ),
              ),
              if (readOnly)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    'Your account is read-only while deletion is pending.',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Detail extends StatelessWidget {
  const _Detail(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 88,
            child: Text(label, style: Theme.of(context).textTheme.bodySmall),
          ),
          Expanded(child: Text(value)),
        ],
      ),
    );
  }
}

class _ReasonDialog extends StatefulWidget {
  const _ReasonDialog({required this.wholeTransfer});

  final bool wholeTransfer;

  @override
  State<_ReasonDialog> createState() => _ReasonDialogState();
}

class _ReasonDialogState extends State<_ReasonDialog> {
  final _formKey = GlobalKey<FormState>();
  final _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(
        widget.wholeTransfer ? 'Reverse this transfer?' : 'Reverse this entry?',
      ),
      content: Form(
        autovalidateMode: AutovalidateMode.onUserInteraction,
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.wholeTransfer
                  ? 'Both sides are reversed together: the money goes back to the account it came from. '
                        'The originals stay in your history.'
                  : 'The original stays in your history. A new entry is added that cancels its effect on the balance.',
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _reason,
              decoration: const InputDecoration(labelText: 'Reason'),
              validator: Validators.reason,
              textCapitalization: TextCapitalization.sentences,
              autofocus: true,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
          onPressed: () {
            if (_formKey.currentState!.validate()) {
              Navigator.pop(context, _reason.text.trim());
            }
          },
          child: const Text('Reverse'),
        ),
      ],
    );
  }
}

class _CategoryDialog extends StatefulWidget {
  const _CategoryDialog({required this.categories, required this.currentId});

  final List<Category> categories;
  final String? currentId;

  @override
  State<_CategoryDialog> createState() => _CategoryDialogState();
}

class _CategoryDialogState extends State<_CategoryDialog> {
  late String? _selected = widget.currentId;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Choose a category'),
      content: SizedBox(
        width: double.maxFinite,
        child: ListView(
          shrinkWrap: true,
          children: [
            RadioGroup<String?>(
              groupValue: _selected,
              onChanged: (v) => setState(() => _selected = v),
              child: Column(
                children: [
                  const RadioListTile<String?>(
                    value: null,
                    title: Text('No category'),
                  ),
                  for (final c in widget.categories)
                    RadioListTile<String?>(value: c.id, title: Text(c.name)),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
          onPressed: () => Navigator.pop(context, (id: _selected)),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
