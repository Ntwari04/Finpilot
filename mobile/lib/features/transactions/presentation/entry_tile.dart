import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../app/design_tokens.dart';
import '../../../shared/widgets/amount_text.dart';
import '../../../shared/widgets/surfaces.dart';
import '../domain/ledger.dart';

IconData iconForType(TransactionType type) => switch (type) {
  TransactionType.income => Icons.south_west,
  TransactionType.expense => Icons.north_east,
  TransactionType.transferIn || TransactionType.transferOut => Icons.swap_horiz,
  TransactionType.refund => Icons.undo,
  TransactionType.fee => Icons.receipt_long_outlined,
  TransactionType.interest => Icons.percent,
  TransactionType.reconciliationAdjustment => Icons.balance,
  TransactionType.reversal => Icons.history,
};

/// The headline for an entry: what the person wrote, otherwise a description of the kind of entry.
String entryTitle(LedgerEntry entry, Map<String, String> accountNames) {
  final text = entry.description?.trim();
  switch (entry.type) {
    case TransactionType.transferOut:
      final to = accountNames[entry.counterpartAccountId];
      return to == null ? 'Transfer out' : 'Transfer to $to';
    case TransactionType.transferIn:
      final from = accountNames[entry.counterpartAccountId];
      return from == null ? 'Transfer in' : 'Transfer from $from';
    default:
      return (text == null || text.isEmpty) ? entry.type.label : text;
  }
}

final _dateFormat = DateFormat.yMMMd().add_jm();

class EntryTile extends StatelessWidget {
  const EntryTile({
    super.key,
    required this.entry,
    required this.accountNames,
    this.showAccount = false,
    this.onTap,
  });

  final LedgerEntry entry;
  final Map<String, String> accountNames;
  final bool showAccount;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final parts = <String>[
      entry.type.label,
      if (showAccount && accountNames[entry.accountId] != null)
        accountNames[entry.accountId]!,
      _dateFormat.format(entry.date),
    ];

    return ListTile(
      onTap: onTap,
      leading: IconBubble(
        iconForType(entry.type),
        color: entry.signedAmount.isNegative
            ? AppColors.amber
            : AppColors.primary,
      ),
      title: Text(
        entryTitle(entry, accountNames),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(parts.join(' · ')),
      trailing: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          SignedAmountText(entry.signedAmount),
          if (entry.isReversed)
            Text('Reversed', style: theme.textTheme.labelSmall),
        ],
      ),
    );
  }
}
