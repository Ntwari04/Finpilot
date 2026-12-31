import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import '../../../core/errors/data_failure.dart';
import '../../../shared/money/money.dart';
import '../../../shared/validation/validators.dart';
import '../../../shared/widgets/amount_text.dart';
import '../../accounts/domain/account.dart';
import '../../accounts/presentation/accounts_providers.dart';
import '../../auth/presentation/auth_scaffold.dart';
import '../../profile/presentation/profile_providers.dart';
import '../../transactions/presentation/transactions_providers.dart';
import '../domain/reconciliation.dart';
import 'reconciliation_providers.dart';
import '../../../shared/widgets/label_value_row.dart';
import '../../../shared/widgets/safe_padding.dart';

enum _Stage { enter, review, done }

/// Checks an account against a balance the person has seen elsewhere (a bank app, a statement, the cash in
/// hand). Three steps: enter the balance, review exactly what would change, confirm. Nothing is written
/// until the person confirms, and a typed balance can never adjust the ledger without that review.
class ReconcileScreen extends ConsumerStatefulWidget {
  const ReconcileScreen({super.key, required this.accountId});

  final String accountId;

  @override
  ConsumerState<ReconcileScreen> createState() => _ReconcileScreenState();
}

class _ReconcileScreenState extends ConsumerState<ReconcileScreen> {
  final _formKey = GlobalKey<FormState>();
  final _balance = TextEditingController();
  final _reference = TextEditingController();

  _Stage _stage = _Stage.enter;
  ReconciliationPreview? _preview;
  Money? _observed;

  /// One id per confirmation intent. It is replaced whenever a new comparison is shown, and kept when a
  /// confirmation is retried after a dropped connection, so a retry can never record the check twice.
  String _operationId = const Uuid().v4();

  bool _busy = false;
  String? _error;
  String? _notice;

  @override
  void dispose() {
    _balance.dispose();
    _reference.dispose();
    super.dispose();
  }

  Future<void> _loadPreview(Money observed) async {
    final preview = await ref
        .read(reconciliationRepositoryProvider)
        .preview(accountId: widget.accountId, observed: observed);
    _observed = observed;
    _preview = preview;
    _operationId = const Uuid().v4();
  }

  Future<void> _check() async {
    if (_busy || !_formKey.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    try {
      final entered = Money.tryParseSigned(_balance.text)!;
      // For a card the person types what they owe, which is a balance below zero.
      final card =
          ref
              .read(accountsProvider)
              .asData
              ?.value
              .any((a) => a.id == widget.accountId && a.isCard) ??
          false;
      await _loadPreview(card ? -entered : entered);
      if (mounted) setState(() => _stage = _Stage.review);
    } on DataFailure catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirm() async {
    final preview = _preview;
    final observed = _observed;
    if (_busy || preview == null || observed == null) return;
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    try {
      await ref
          .read(reconciliationRepositoryProvider)
          .confirm(
            operationId: _operationId,
            accountId: widget.accountId,
            observed: observed,
            expectedCalculated: preview.calculated,
            reference: _reference.text,
          );
      invalidateLedger(ref);
      ref.invalidate(reconciliationHistoryProvider(widget.accountId));
      if (mounted) setState(() => _stage = _Stage.done);
    } on DataFailure catch (e) {
      if (!mounted) return;
      if (e.code == DataFailureCode.balanceChanged) {
        // The ledger moved since the comparison was shown. Nothing was recorded; show the new comparison.
        try {
          await _loadPreview(observed);
          if (mounted) {
            setState(
              () => _notice =
                  'Your account changed while you were checking, so the comparison was refreshed. '
                  'Review it again before confirming.',
            );
          }
        } on DataFailure catch (again) {
          if (mounted) setState(() => _error = again.message);
        }
      } else {
        setState(() {
          _error = e.message;
          if (e.code == DataFailureCode.idempotencyReused) {
            _operationId = const Uuid().v4();
          }
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final accounts = ref.watch(accountsProvider).asData?.value ?? const [];
    Account? account;
    for (final a in accounts) {
      if (a.id == widget.accountId) account = a;
    }
    final readOnly = ref.watch(readOnlyProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(
          account == null ? 'Check balance' : 'Check ${account.name}',
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24).plusBottomInset(context),
          child: readOnly && _stage != _Stage.done
              ? const Text(
                  'Your account is read-only while deletion is pending, so balances cannot be checked.',
                )
              : switch (_stage) {
                  _Stage.enter => _buildEnter(context, account),
                  _Stage.review => _buildReview(context, account),
                  _Stage.done => _buildDone(context),
                },
        ),
      ),
    );
  }

  Widget _buildEnter(BuildContext context, Account? account) {
    return Form(
      autovalidateMode: AutovalidateMode.onUserInteraction,
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Enter the balance you can see for this account right now: in your bank or mobile-money '
            'app, on a statement, or the cash you are holding.',
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          if (account != null) ...[
            const SizedBox(height: 12),
            Text(
              'FinPilot currently calculates ${account.balance.format()}.',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ],
          const SizedBox(height: 24),
          TextFormField(
            controller: _balance,
            decoration: InputDecoration(
              labelText: account?.isCard ?? false
                  ? 'Amount you owe (RWF)'
                  : 'Actual balance (RWF)',
              helperText: account?.isCard ?? false
                  ? 'Use a minus sign only if the card is in credit'
                  : 'Use a minus sign if the account is overdrawn',
            ),
            keyboardType: const TextInputType.numberWithOptions(signed: true),
            textInputAction: TextInputAction.next,
            validator: Validators.signedAmount,
            autofocus: true,
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _reference,
            decoration: const InputDecoration(
              labelText: 'Where did this balance come from? (optional)',
              helperText: 'For example: Bank app, 1 Dec',
            ),
            validator: (v) =>
                (v ?? '').length > 200 ? 'Use 200 characters or fewer.' : null,
            textInputAction: TextInputAction.done,
            onFieldSubmitted: (_) => _check(),
          ),
          const SizedBox(height: 24),
          if (_error != null) FormErrorText(_error!),
          FilledButton(
            onPressed: _busy ? null : _check,
            child: _busy
                ? const SizedBox(
                    height: 20,
                    width: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Compare'),
          ),
        ],
      ),
    );
  }

  Widget _buildReview(BuildContext context, Account? account) {
    final theme = Theme.of(context);
    final preview = _preview!;
    final difference = preview.difference;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_notice != null)
          Card(
            color: theme.colorScheme.tertiaryContainer,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  _notice!,
                  style: TextStyle(
                    color: theme.colorScheme.onTertiaryContainer,
                  ),
                ),
              ),
            ),
          ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _Row('FinPilot calculates', preview.calculated.format()),
                const SizedBox(height: 8),
                _Row('You entered', preview.observed.format()),
                const Divider(height: 24),
                LabelValueRow(
                  children: [
                    Text('Difference', style: theme.textTheme.titleMedium),
                    SignedAmountText(
                      difference,
                      style: theme.textTheme.titleMedium,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          preview.willAdjust
              ? 'Confirming adds a balance adjustment of ${SignedAmountText.format(difference)} to '
                    '${account?.name ?? 'this account'}, so the calculated balance matches what you entered. '
                    'The adjustment is recorded on its own and is not counted as income or spending.'
              : 'The balances match. Confirming records this check in the history without changing anything.',
          style: theme.textTheme.bodyMedium,
        ),
        const SizedBox(height: 24),
        if (_error != null) FormErrorText(_error!),
        FilledButton(
          onPressed: _busy ? null : _confirm,
          child: _busy
              ? const SizedBox(
                  height: 20,
                  width: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(
                  preview.willAdjust ? 'Confirm adjustment' : 'Record check',
                ),
        ),
        const SizedBox(height: 12),
        OutlinedButton(
          onPressed: _busy
              ? null
              : () => setState(() {
                  _stage = _Stage.enter;
                  _error = null;
                  _notice = null;
                }),
          child: const Text('Change the amount'),
        ),
      ],
    );
  }

  Widget _buildDone(BuildContext context) {
    final preview = _preview!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Icon(
          Icons.check_circle_outline,
          size: 64,
          color: Theme.of(context).colorScheme.primary,
          semanticLabel: '',
        ),
        const SizedBox(height: 16),
        Semantics(
          header: true,
          child: Text(
            preview.willAdjust ? 'Balance updated' : 'Balance confirmed',
            style: Theme.of(context).textTheme.headlineSmall,
            textAlign: TextAlign.center,
          ),
        ),
        const SizedBox(height: 12),
        Text(
          preview.willAdjust
              ? 'An adjustment of ${SignedAmountText.format(preview.difference)} was recorded. '
                    'The balance is now ${preview.observed.format()}.'
              : 'The balance is ${preview.observed.format()}, as you entered.',
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        FilledButton(onPressed: () => context.pop(), child: const Text('Done')),
      ],
    );
  }
}

class _Row extends StatelessWidget {
  const _Row(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return LabelValueRow(children: [Text(label), Text(value)]);
  }
}
