import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/errors/data_failure.dart';
import '../../../shared/money/money.dart';
import '../../../shared/validation/validators.dart';
import '../../accounts/domain/account.dart';
import '../../accounts/presentation/accounts_providers.dart';
import '../../auth/presentation/auth_scaffold.dart';
import '../../profile/presentation/profile_providers.dart';
import '../../transactions/domain/ledger.dart';
import '../../transactions/presentation/transactions_providers.dart';
import '../domain/recurring.dart';
import '../../../shared/widgets/safe_padding.dart';
import 'bills_providers.dart';

/// Creates a schedule, or edits the one named by [itemId].
class ScheduleFormScreen extends ConsumerWidget {
  const ScheduleFormScreen({super.key, this.itemId});

  final String? itemId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final overview = ref.watch(recurringOverviewProvider);
    final accounts = ref.watch(accountsProvider);
    final editing = itemId != null;

    return Scaffold(
      appBar: AppBar(title: Text(editing ? 'Edit schedule' : 'Add schedule')),
      body: overview.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => Center(
          child: FilledButton(
            onPressed: () => ref.invalidate(recurringOverviewProvider),
            child: const Text('Try again'),
          ),
        ),
        data: (o) {
          final item = editing
              ? o.items.where((i) => i.id == itemId).firstOrNull
              : null;
          if (editing && item == null) {
            return const Center(
              child: Text('That schedule could not be found.'),
            );
          }
          return _Form(
            item: item,
            today: o.today,
            accounts: accounts.asData?.value ?? const [],
          );
        },
      ),
    );
  }
}

class _Form extends ConsumerStatefulWidget {
  const _Form({
    required this.item,
    required this.today,
    required this.accounts,
  });

  final RecurringItem? item;
  final DateTime today;
  final List<Account> accounts;

  @override
  ConsumerState<_Form> createState() => _FormState();
}

class _FormState extends ConsumerState<_Form> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name = TextEditingController(
    text: widget.item?.name ?? '',
  );
  late final TextEditingController _amount = TextEditingController(
    text: widget.item == null ? '' : '${widget.item!.amount.amount}',
  );
  late RecurringKind _kind = widget.item?.kind ?? RecurringKind.bill;
  late RecurringFrequency _frequency =
      widget.item?.frequency ?? RecurringFrequency.monthly;
  late DateTime _start = widget.item?.startDate ?? widget.today;
  late String? _accountId = widget.item?.accountId;
  late String? _categoryId = widget.item?.categoryId;
  bool _busy = false;
  String? _error;

  bool get _editing => widget.item != null;
  bool get _cancelled => widget.item?.isCancelled ?? false;

  @override
  void dispose() {
    _name.dispose();
    _amount.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final first = DateTime(
      widget.today.year,
      widget.today.month,
      widget.today.day,
    ).subtract(const Duration(days: 366));
    final last = DateTime(
      widget.today.year + 3,
      widget.today.month,
      widget.today.day,
    );
    final picked = await showDatePicker(
      context: context,
      initialDate: _start.isBefore(first)
          ? first
          : (_start.isAfter(last) ? last : _start),
      firstDate: _start.isBefore(first) ? _start : first,
      lastDate: last,
    );
    if (picked != null) setState(() => _start = picked);
  }

  Future<void> _save() async {
    if (_busy || !_formKey.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final repo = ref.read(recurringRepositoryProvider);
    try {
      if (_editing) {
        await repo.update(
          id: widget.item!.id,
          name: _name.text.trim(),
          amount: Money.tryParse(_amount.text)!,
          frequency: _frequency,
          startDate: _start,
          accountId: _accountId,
          categoryId: _categoryId,
        );
      } else {
        await repo.create(
          kind: _kind,
          name: _name.text.trim(),
          amount: Money.tryParse(_amount.text)!,
          frequency: _frequency,
          startDate: _start,
          accountId: _accountId,
          categoryId: _categoryId,
        );
      }
      refreshRecurring(ref);
      if (mounted) context.pop();
    } on DataFailure catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setStatus(RecurringStatus status) async {
    if (status == RecurringStatus.cancelled) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Cancel this schedule?'),
          content: const Text(
            'No more due dates will be created. Payments already recorded stay in your history. '
            'A cancelled schedule cannot be restarted; you would add a new one.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Keep it'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Cancel schedule'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(recurringRepositoryProvider)
          .setStatus(widget.item!.id, status);
      refreshRecurring(ref);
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
    final categories =
        ref.watch(categoriesProvider).asData?.value ?? const <Category>[];
    final wanted = _kind == RecurringKind.income
        ? CategoryKind.income
        : CategoryKind.expense;
    final options = categories.where((c) => c.kind == wanted).toList();
    final locked = _busy || readOnly || _cancelled;
    final accountIds = widget.accounts.map((a) => a.id).toSet();

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24).plusBottomInset(context),
        child: Form(
          autovalidateMode: AutovalidateMode.onUserInteraction,
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_cancelled)
                const Padding(
                  padding: EdgeInsets.only(bottom: 16),
                  child: Text(
                    'This schedule was cancelled. It stays here as history and cannot be changed.',
                  ),
                ),
              SegmentedButton<RecurringKind>(
                segments: [
                  for (final k in RecurringKind.values)
                    ButtonSegment(value: k, label: Text(k.label)),
                ],
                selected: {_kind},
                onSelectionChanged: (_editing || locked)
                    ? null
                    : (s) => setState(() {
                        _kind = s.first;
                        _categoryId = null;
                      }),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _name,
                enabled: !locked,
                decoration: InputDecoration(
                  labelText: _kind == RecurringKind.income
                      ? 'Name, for example Salary'
                      : 'Name, for example Rent',
                ),
                textCapitalization: TextCapitalization.sentences,
                validator: (v) {
                  final t = v?.trim() ?? '';
                  if (t.isEmpty) return 'Enter a name.';
                  if (t.length > 80) return 'Use 80 characters or fewer.';
                  return null;
                },
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _amount,
                enabled: !locked,
                decoration: const InputDecoration(
                  labelText: 'Expected amount (RWF)',
                ),
                keyboardType: TextInputType.number,
                validator: Validators.positiveAmount,
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<RecurringFrequency>(
                isExpanded: true,
                initialValue: _frequency,
                decoration: const InputDecoration(labelText: 'How often'),
                items: [
                  for (final f in RecurringFrequency.values)
                    DropdownMenuItem(value: f, child: Text(f.label)),
                ],
                onChanged: locked
                    ? null
                    : (f) => setState(() => _frequency = f ?? _frequency),
              ),
              const SizedBox(height: 16),
              InkWell(
                onTap: locked ? null : _pickDate,
                child: InputDecorator(
                  decoration: InputDecoration(
                    labelText: _editing ? 'Schedule starts' : 'First due date',
                    suffixIcon: const Icon(Icons.calendar_today_outlined),
                  ),
                  child: Text(DateFormat.yMMMd().format(_start)),
                ),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String?>(
                isExpanded: true,
                initialValue: accountIds.contains(_accountId)
                    ? _accountId
                    : null,
                decoration: InputDecoration(
                  labelText: _kind == RecurringKind.income
                      ? 'Usually received into (optional)'
                      : 'Usually paid from (optional)',
                ),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('No usual account'),
                  ),
                  for (final a in widget.accounts)
                    DropdownMenuItem<String?>(value: a.id, child: Text(a.name)),
                ],
                onChanged: locked
                    ? null
                    : (id) => setState(() => _accountId = id),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String?>(
                isExpanded: true,
                key: ValueKey('category-$wanted'),
                initialValue: options.any((c) => c.id == _categoryId)
                    ? _categoryId
                    : null,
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
                onChanged: locked
                    ? null
                    : (id) => setState(() => _categoryId = id),
              ),
              if (_editing && !_cancelled) ...[
                const SizedBox(height: 12),
                Text(
                  'Changes apply to due dates that are still ahead. Anything already due, or already paid, keeps what was expected then.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
              const SizedBox(height: 24),
              if (_error != null) FormErrorText(_error!),
              if (!_cancelled)
                FilledButton(
                  onPressed: locked ? null : _save,
                  child: _busy
                      ? const SizedBox(
                          height: 20,
                          width: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(_editing ? 'Save changes' : 'Add schedule'),
                ),
              if (_editing && !_cancelled) ...[
                const SizedBox(height: 12),
                if (widget.item!.status == RecurringStatus.active)
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 48),
                    ),
                    onPressed: locked
                        ? null
                        : () => _setStatus(RecurringStatus.paused),
                    child: const Text('Pause'),
                  )
                else
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 48),
                    ),
                    onPressed: locked
                        ? null
                        : () => _setStatus(RecurringStatus.active),
                    child: const Text('Resume'),
                  ),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: locked
                      ? null
                      : () => _setStatus(RecurringStatus.cancelled),
                  child: const Text('Cancel this schedule'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
