import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/errors/data_failure.dart';
import '../../../shared/money/money.dart';
import '../../../shared/validation/validators.dart';
import '../../auth/presentation/auth_scaffold.dart';
import '../../transactions/domain/ledger.dart';
import '../../transactions/presentation/transactions_providers.dart';
import '../domain/budget.dart';
import '../../bills/presentation/bills_providers.dart';
import 'budget_providers.dart';
import 'plan_tab.dart';

/// Sets how much of the month's money goes to a category. The dialog says how much can still be assigned, so
/// the limit is never a surprise; the server enforces it regardless.
Future<void> showAllocationEditor(
  BuildContext context,
  WidgetRef ref, {
  required BudgetStatus status,
  required String categoryId,
  required String categoryName,
  required Money current,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _AllocationDialog(
      status: status,
      categoryId: categoryId,
      categoryName: categoryName,
      current: current,
    ),
  );
}

class _AllocationDialog extends ConsumerStatefulWidget {
  const _AllocationDialog({
    required this.status,
    required this.categoryId,
    required this.categoryName,
    required this.current,
  });

  final BudgetStatus status;
  final String categoryId;
  final String categoryName;
  final Money current;

  @override
  ConsumerState<_AllocationDialog> createState() => _AllocationDialogState();
}

class _AllocationDialogState extends ConsumerState<_AllocationDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _amount = TextEditingController(
    text: widget.current.amount > 0 ? '${widget.current.amount}' : '',
  );
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  /// The most this category can be set to: what is left to assign, plus what it already has.
  Money get _ceiling =>
      Money(widget.status.unallocated.amount + widget.current.amount);

  Future<void> _save(Money amount) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(budgetRepositoryProvider)
          .setAllocation(
            month: widget.status.month,
            categoryId: widget.categoryId,
            amount: amount,
          );
      ref.invalidate(budgetStatusProvider);
      if (mounted) Navigator.pop(context);
    } on DataFailure catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ceiling = _ceiling;
    return AlertDialog(
      title: Text(widget.categoryName),
      content: Form(
        autovalidateMode: AutovalidateMode.onUserInteraction,
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextFormField(
              controller: _amount,
              decoration: InputDecoration(
                labelText: 'Amount for this month (RWF)',
                helperText: ceiling.amount > 0
                    ? 'You can assign up to ${ceiling.format()}'
                    : 'There is nothing left to assign. Lower another category first.',
              ),
              keyboardType: TextInputType.number,
              autofocus: true,
              validator: Validators.positiveAmount,
              onFieldSubmitted: (_) => _submit(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              FormErrorText(_error!),
            ],
          ],
        ),
      ),
      actions: [
        if (widget.current.amount > 0)
          TextButton(
            onPressed: _busy ? null : () => _save(Money.zero),
            child: const Text('Remove'),
          ),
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

  void _submit() {
    if (_busy || !_formKey.currentState!.validate()) return;
    _save(Money.tryParse(_amount.text)!);
  }
}

/// Lists the spending categories that have no allocation yet, then opens the allocation editor.
Future<void> showAddCategorySheet(BuildContext context, WidgetRef ref) async {
  final month = ref.read(budgetMonthProvider);
  BudgetStatus status;
  try {
    status = await ref.read(budgetStatusProvider(month).future);
  } catch (_) {
    return;
  }
  if (!context.mounted) return;

  List<Category> categories;
  try {
    categories = await ref.read(categoriesProvider.future);
  } catch (_) {
    return;
  }
  if (!context.mounted) return;
  final used = {for (final c in status.categories) c.categoryId};
  final choices = [
    for (final c in expenseCategories(categories))
      if (!used.contains(c.id)) c,
  ];

  final picked = await showModalBottomSheet<({String id, String name})>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.7,
        ),
        child: choices.isEmpty
            ? const Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'Every spending category already has money assigned this month.',
                ),
              )
            : ListView(
                shrinkWrap: true,
                children: [
                  const Padding(
                    padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
                    child: Text('Choose a category'),
                  ),
                  for (final c in choices)
                    ListTile(
                      title: Text(c.name),
                      onTap: () =>
                          Navigator.pop(context, (id: c.id, name: c.name)),
                    ),
                ],
              ),
      ),
    ),
  );
  if (picked == null || !context.mounted) return;

  await showAllocationEditor(
    context,
    ref,
    status: status,
    categoryId: picked.id,
    categoryName: picked.name,
    current: Money.zero,
  );
}

/// Switches the month to planning mode with an expected income. The dialog says plainly that it is a forecast.
Future<void> showPlanningEditor(
  BuildContext context,
  WidgetRef ref,
  BudgetStatus status,
) {
  return showDialog<void>(
    context: context,
    builder: (_) => _PlanningDialog(status: status),
  );
}

class _PlanningDialog extends ConsumerStatefulWidget {
  const _PlanningDialog({required this.status});

  final BudgetStatus status;

  @override
  ConsumerState<_PlanningDialog> createState() => _PlanningDialogState();
}

class _PlanningDialogState extends ConsumerState<_PlanningDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _income = TextEditingController(
    text: (widget.status.plannedIncome?.amount ?? 0) > 0
        ? '${widget.status.plannedIncome!.amount}'
        : '',
  );
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _income.dispose();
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
          .read(budgetRepositoryProvider)
          .setMode(
            month: widget.status.month,
            mode: BudgetMode.planning,
            plannedIncome: Money.tryParse(_income.text),
          );
      ref.invalidate(budgetStatusProvider);
      if (mounted) Navigator.pop(context);
    } on DataFailure catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheduled = ref
        .watch(monthScheduleProvider(widget.status.month))
        .asData
        ?.value;
    return AlertDialog(
      title: const Text('Plan with expected income'),
      content: Form(
        autovalidateMode: AutovalidateMode.onUserInteraction,
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Enter the income you expect this month. It is a forecast: it is not money you have, it is never '
              'counted as received, and it does not change any balance. It only lets you plan ahead.',
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _income,
              decoration: const InputDecoration(
                labelText: 'Expected income (RWF)',
              ),
              keyboardType: TextInputType.number,
              autofocus: true,
              validator: Validators.positiveAmount,
              onFieldSubmitted: (_) => _submit(),
            ),
            if (scheduled != null && scheduled.scheduledIncome.amount > 0)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: _busy
                      ? null
                      : () => setState(
                          () => _income.text =
                              '${scheduled.scheduledIncome.amount}',
                        ),
                  child: Text(
                    'Use ${scheduled.scheduledIncome.format()} from your schedules',
                  ),
                ),
              ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              FormErrorText(_error!),
            ],
          ],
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
          child: const Text('Plan'),
        ),
      ],
    );
  }
}

/// Leaves planning mode: only income that has been received can be assigned again.
Future<void> switchToReceivedIncome(
  BuildContext context,
  WidgetRef ref,
  BudgetStatus status,
) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    await ref
        .read(budgetRepositoryProvider)
        .setMode(month: status.month, mode: BudgetMode.received);
    ref.invalidate(budgetStatusProvider);
  } on DataFailure catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(e.message)));
  }
}
