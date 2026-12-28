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
import '../domain/savings_goal.dart';
import '../../../shared/widgets/safe_padding.dart';
import 'goals_providers.dart';

/// Creates a goal, or edits the one named by [goalId].
class GoalFormScreen extends ConsumerWidget {
  const GoalFormScreen({super.key, this.goalId});

  final String? goalId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final overview = ref.watch(goalsProvider);
    final accounts = ref.watch(accountsProvider);
    final editing = goalId != null;

    return Scaffold(
      appBar: AppBar(title: Text(editing ? 'Edit goal' : 'Add goal')),
      body: overview.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => Center(
          child: FilledButton(
            onPressed: () => ref.invalidate(goalsProvider),
            child: const Text('Try again'),
          ),
        ),
        data: (o) {
          final goal = editing
              ? o.goals.where((g) => g.id == goalId).firstOrNull
              : null;
          if (editing && goal == null) {
            return const Center(child: Text('That goal could not be found.'));
          }
          return _Form(
            goal: goal,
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
    required this.goal,
    required this.today,
    required this.accounts,
  });

  final SavingsGoal? goal;
  final DateTime today;
  final List<Account> accounts;

  @override
  ConsumerState<_Form> createState() => _FormState();
}

class _FormState extends ConsumerState<_Form> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name = TextEditingController(
    text: widget.goal?.name ?? '',
  );
  late final TextEditingController _target = TextEditingController(
    text: widget.goal == null ? '' : '${widget.goal!.target.amount}',
  );
  late DateTime? _date = widget.goal?.targetDate;
  late String? _accountId = widget.goal?.accountId;
  bool _busy = false;
  String? _error;

  bool get _editing => widget.goal != null;

  @override
  void dispose() {
    _name.dispose();
    _target.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final today = DateTime(
      widget.today.year,
      widget.today.month,
      widget.today.day,
    );
    final current = _date;
    final picked = await showDatePicker(
      context: context,
      initialDate: current ?? today.add(const Duration(days: 90)),
      firstDate: (current != null && current.isBefore(today)) ? current : today,
      lastDate: DateTime(today.year + 50, today.month, today.day),
    );
    if (picked != null) setState(() => _date = picked);
  }

  Future<void> _save() async {
    if (_busy || !_formKey.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final repo = ref.read(goalsRepositoryProvider);
    try {
      if (_editing) {
        await repo.update(
          id: widget.goal!.id,
          name: _name.text.trim(),
          target: Money.tryParse(_target.text)!,
          targetDate: _date,
          accountId: _accountId,
        );
      } else {
        await repo.create(
          name: _name.text.trim(),
          target: Money.tryParse(_target.text)!,
          targetDate: _date,
          accountId: _accountId,
        );
      }
      refreshGoals(ref);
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
              TextFormField(
                controller: _name,
                enabled: !locked,
                decoration: const InputDecoration(
                  labelText: 'What are you saving for?',
                ),
                textCapitalization: TextCapitalization.sentences,
                validator: (v) {
                  final t = v?.trim() ?? '';
                  if (t.isEmpty) return 'Enter a name for the goal.';
                  if (t.length > 80) return 'Use 80 characters or fewer.';
                  return null;
                },
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _target,
                enabled: !locked,
                decoration: const InputDecoration(
                  labelText: 'Target amount (RWF)',
                ),
                keyboardType: TextInputType.number,
                validator: Validators.positiveAmount,
              ),
              const SizedBox(height: 16),
              InkWell(
                onTap: locked ? null : _pickDate,
                child: InputDecorator(
                  decoration: InputDecoration(
                    labelText: 'Target date (optional)',
                    suffixIcon: _date == null
                        ? const Icon(Icons.calendar_today_outlined)
                        : IconButton(
                            tooltip: 'Remove the target date',
                            icon: const Icon(Icons.clear),
                            onPressed: locked
                                ? null
                                : () => setState(() => _date = null),
                          ),
                  ),
                  child: Text(
                    _date == null
                        ? 'No target date'
                        : DateFormat.yMMMd().format(_date!),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String?>(
                isExpanded: true,
                initialValue: accountIds.contains(_accountId)
                    ? _accountId
                    : null,
                decoration: const InputDecoration(
                  labelText: 'Kept in (optional)',
                  helperText:
                      'Only used to suggest which transfers the goal can be based on.',
                ),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('No particular account'),
                  ),
                  for (final a in widget.accounts)
                    DropdownMenuItem<String?>(value: a.id, child: Text(a.name)),
                ],
                onChanged: locked
                    ? null
                    : (id) => setState(() => _accountId = id),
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
                    : Text(_editing ? 'Save changes' : 'Add goal'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
