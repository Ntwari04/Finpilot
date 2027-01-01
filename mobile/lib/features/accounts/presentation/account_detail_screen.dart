import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../app/router_redirect.dart';
import '../../../core/errors/data_failure.dart';
import '../../detections/presentation/detections_providers.dart';
import '../../profile/presentation/profile_providers.dart';
import '../../reconciliation/presentation/reconciliation_providers.dart';
import '../../transactions/presentation/activity_list.dart';
import '../../transactions/presentation/transactions_providers.dart';
import '../domain/account.dart';
import 'account_tile.dart';
import 'accounts_providers.dart';
import '../../../shared/widgets/surfaces.dart';

class AccountDetailScreen extends ConsumerWidget {
  const AccountDetailScreen({super.key, required this.accountId});

  final String accountId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accounts = ref.watch(accountsProvider);
    Account? account;
    for (final a in accounts.asData?.value ?? const <Account>[]) {
      if (a.id == accountId) account = a;
    }

    if (account == null) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(
          child: accounts.isLoading
              ? const CircularProgressIndicator(semanticsLabel: 'Loading')
              : const Text('This account could not be found.'),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(account.name),
        actions: [_Menu(account: account)],
      ),
      body: ActivityList(
        accountId: accountId,
        header: _Header(account: account),
        emptyMessage: 'No transactions in this account yet.',
      ),
    );
  }
}

class _Header extends ConsumerWidget {
  const _Header({required this.account});

  final Account account;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final readOnly = ref.watch(readOnlyProvider);

    return Padding(
      padding: const EdgeInsets.all(16),
      child: GlowCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                IconBubble(iconForAccountType(account.type), size: 40),
                const SizedBox(width: 12),
                Text(
                  account.isCard && !account.balance.isPositive
                      ? 'You owe'
                      : 'Balance',
                  style: theme.textTheme.labelLarge,
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              account.isCard && !account.balance.isPositive
                  ? account.owed.format()
                  : account.balance.format(),
              style: theme.textTheme.headlineMedium?.copyWith(
                color: account.isOverdrawn ? theme.colorScheme.error : null,
              ),
            ),
            if (account.isOverdrawn)
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: OverdrawnChip(),
              ),
            const SizedBox(height: 8),
            if (account.availableCredit != null)
              Text(
                'Available ${account.availableCredit!.format()} of ${account.creditLimit!.format()}',
                style: theme.textTheme.bodyMedium,
              ),
            if (account.dueDay != null)
              Text(
                'Payment due on day ${account.dueDay} of each month',
                style: theme.textTheme.bodyMedium,
              ),
            Text(
              'Opening balance ${account.openingBalance.format()}',
              style: theme.textTheme.bodySmall,
            ),
            _LastCheck(accountId: account.id),
            _MessageBalanceNote(accountId: account.id, card: account.isCard),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 48),
                    ),
                    onPressed: readOnly
                        ? null
                        : () => context.push(
                            Routes.transactionNew(accountId: account.id),
                          ),
                    icon: const Icon(Icons.add),
                    label: const Text('Add'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 48),
                    ),
                    onPressed: readOnly
                        ? null
                        : () => context.push(
                            Routes.transferNew(fromAccountId: account.id),
                          ),
                    icon: const Icon(Icons.swap_horiz),
                    label: const Text('Transfer'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Menu extends ConsumerWidget {
  const _Menu({required this.account});

  final Account account;

  Future<void> _archive(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Archive ${account.name}?'),
        content: Text(
          'The account is hidden from your lists and can no longer receive entries. '
          'Its history is kept.'
          '${account.balance.amount == 0 ? '' : ' Its balance of ${account.balance.format()} will no longer be counted in your total.'}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Archive'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    final router = GoRouter.of(context);
    try {
      await ref.read(accountsRepositoryProvider).archive(account.id);
      invalidateLedger(ref);
      router.pop();
    } on DataFailure catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final readOnly = ref.watch(readOnlyProvider);
    return PopupMenuButton<String>(
      tooltip: 'Account options',
      onSelected: (value) {
        switch (value) {
          case 'edit':
            context.push(Routes.accountEdit(account.id));
          case 'import':
            context.push(Routes.importStatement(account.id));
          case 'imports':
            context.push(Routes.imports(account.id));
          case 'reconcile':
            context.push(Routes.reconcile(account.id));
          case 'history':
            context.push(Routes.reconciliations(account.id));
          case 'archive':
            _archive(context, ref);
        }
      },
      itemBuilder: (_) => [
        PopupMenuItem(
          value: 'edit',
          enabled: !readOnly,
          child: const Text('Edit account'),
        ),
        PopupMenuItem(
          value: 'import',
          enabled: !readOnly,
          child: const Text('Import statement'),
        ),
        const PopupMenuItem(value: 'imports', child: Text('Imports')),
        PopupMenuItem(
          value: 'reconcile',
          enabled: !readOnly,
          child: const Text('Check balance'),
        ),
        const PopupMenuItem(value: 'history', child: Text('Balance checks')),
        PopupMenuItem(
          value: 'archive',
          enabled: !readOnly,
          child: const Text('Archive account'),
        ),
      ],
    );
  }
}

/// Says whether the balance in the latest money message agrees, and offers the usual balance check if not.
class _MessageBalanceNote extends ConsumerWidget {
  const _MessageBalanceNote({required this.accountId, required this.card});

  final String accountId;
  final bool card;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final check = ref.watch(messageBalanceProvider(accountId)).asData?.value;
    if (check == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final when = DateFormat.MMMd().add_jm().format(check.at);
    if (check.matches) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          'Matches the balance in your message of $when.',
          style: theme.textTheme.bodySmall,
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            card
                ? 'Your message of $when means you owe ${(-check.reported).format()}, but FinPilot has '
                      '${(-check.calculated).format()}. Check the card limit, or something may be missing.'
                : 'Your message of $when says ${check.reported.format()}, but FinPilot has '
                      '${check.calculated.format()}. Something may be missing or entered twice.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
          TextButton(
            onPressed: ref.watch(readOnlyProvider)
                ? null
                : () => context.push(Routes.reconcile(accountId)),
            child: const Text('Check balance'),
          ),
        ],
      ),
    );
  }
}

/// "Last checked ..." under the balance, from the most recent balance check (if any).
class _LastCheck extends ConsumerWidget {
  const _LastCheck({required this.accountId});

  final String accountId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final runs = ref
        .watch(reconciliationHistoryProvider(accountId))
        .asData
        ?.value;
    if (runs == null || runs.isEmpty) return const SizedBox.shrink();
    final last = runs.first;
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Text(
        'Last checked ${DateFormat.yMMMd().format(last.createdAt)}',
        style: Theme.of(context).textTheme.bodySmall,
      ),
    );
  }
}
