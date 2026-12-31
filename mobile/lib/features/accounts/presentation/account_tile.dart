import 'package:flutter/material.dart';

import '../../../shared/widgets/surfaces.dart';
import '../domain/account.dart';

IconData iconForAccountType(AccountType type) => switch (type) {
  AccountType.bank => Icons.account_balance_outlined,
  AccountType.mobileMoney => Icons.phone_android,
  AccountType.cash => Icons.payments_outlined,
  AccountType.savings => Icons.savings_outlined,
  AccountType.investment => Icons.trending_up,
  AccountType.creditCard => Icons.credit_card,
  AccountType.other => Icons.account_balance_wallet_outlined,
};

/// A small "Overdrawn" marker. Text, not just colour, so it is clear to everyone.
class OverdrawnChip extends StatelessWidget {
  const OverdrawnChip({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        'Overdrawn',
        style: Theme.of(
          context,
        ).textTheme.labelSmall?.copyWith(color: scheme.onErrorContainer),
      ),
    );
  }
}

class AccountTile extends StatelessWidget {
  const AccountTile({super.key, required this.account, this.onTap});

  final Account account;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final provider = (account.provider ?? '').trim();
    return ListTile(
      onTap: onTap,
      leading: IconBubble(iconForAccountType(account.type)),
      title: Text(account.name, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        provider.isEmpty
            ? account.type.label
            : '${account.type.label} · $provider',
      ),
      trailing: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(
            account.isCard && account.balance.isNegative
                ? 'Owe ${account.owed.format()}'
                : account.balance.format(),
            style: theme.textTheme.titleMedium?.copyWith(
              color: account.isOverdrawn ? theme.colorScheme.error : null,
            ),
          ),
          if (account.isOverdrawn) const OverdrawnChip(),
        ],
      ),
    );
  }
}
