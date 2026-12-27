import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/design_tokens.dart';
import '../../../app/router_redirect.dart';
import '../../../shared/money/money.dart';
import '../../accounts/domain/account.dart';
import '../../accounts/presentation/accounts_providers.dart';
import '../../budgets/presentation/budget_providers.dart';
import 'dashboard_cards.dart' show firstOfMonthNow;

/// The headline of the Overview tab: the total balance, this month's direction and the quick actions.
class BalanceHero extends ConsumerWidget {
  const BalanceHero({
    super.key,
    required this.accounts,
    required this.total,
    required this.count,
    required this.readOnly,
  });

  final AsyncValue<List<Account>> accounts;
  final Money total;
  final int count;
  final bool readOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 26, 16, 20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppRadius.hero),
        border: Border.all(color: AppColors.hairline),
        gradient: const RadialGradient(
          center: Alignment(0, 1.1),
          radius: 1.35,
          colors: [Color(0xFF2F7A3E), AppColors.forestDeep, AppColors.surface],
          stops: [0, 0.6, 1],
        ),
      ),
      child: accounts.when(
        loading: () => const Center(
          child: CircularProgressIndicator(semanticsLabel: 'Loading balances'),
        ),
        error: (_, _) => Column(
          children: [
            const Text('Balances could not be loaded.'),
            TextButton(
              onPressed: () => ref.invalidate(accountsProvider),
              child: const Text('Try again'),
            ),
          ],
        ),
        data: (_) =>
            count == 0 ? _empty(context, theme) : _balance(context, ref, theme),
      ),
    );
  }

  Widget _empty(BuildContext context, ThemeData theme) => Column(
    children: [
      Text('No accounts yet', style: theme.textTheme.titleLarge),
      const SizedBox(height: 8),
      const Text(
        'Add an account to start tracking where your money is.',
        textAlign: TextAlign.center,
      ),
      const SizedBox(height: 16),
      FilledButton(
        style: FilledButton.styleFrom(minimumSize: const Size(200, 52)),
        onPressed: readOnly ? null : () => context.push(Routes.accountNew),
        child: const Text('Add an account'),
      ),
    ],
  );

  Widget _balance(BuildContext context, WidgetRef ref, ThemeData theme) {
    final month = ref
        .watch(budgetStatusProvider(firstOfMonthNow()))
        .asData
        ?.value;
    final change = month == null
        ? 0
        : month.receivedIncome.amount - month.totalSpent.amount;
    return Column(
      children: [
        Text(
          'Total across $count ${count == 1 ? 'account' : 'accounts'}',
          style: theme.textTheme.bodyLarge?.copyWith(
            color: const Color(0xFFD5E2D9),
          ),
        ),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            total.format(),
            style: theme.textTheme.displaySmall?.copyWith(
              fontSize: 42,
              color: total.isNegative ? theme.colorScheme.error : null,
            ),
          ),
        ),
        if (change != 0) ...[
          const SizedBox(height: 10),
          _ChangePill(change: change),
        ],
        const SizedBox(height: 22),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: FilledButton(
                style: _quickStyle,
                onPressed: readOnly
                    ? null
                    : () => context.push(Routes.transactionNew()),
                child: const _QuickAction(Icons.add, 'Transaction'),
              ),
            ),
            Expanded(
              child: OutlinedButton(
                style: _quickStyle,
                onPressed: (readOnly || count < 2)
                    ? null
                    : () => context.push(Routes.transferNew()),
                child: const _QuickAction(Icons.swap_horiz, 'Transfer'),
              ),
            ),
            Expanded(
              child: TextButton(
                style: _quickStyle,
                onPressed: () => context.push(Routes.reports),
                child: const _QuickAction(Icons.insights_outlined, 'Reports'),
              ),
            ),
            Expanded(
              child: TextButton(
                style: _quickStyle,
                onPressed: () => context.push(Routes.aiManager),
                child: const _QuickAction(Icons.auto_awesome_outlined, 'AI'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Buttons drawn as a circle with a label underneath; the whole column is the touch target.
final _quickStyle = ButtonStyle(
  minimumSize: const WidgetStatePropertyAll(Size(48, 88)),
  padding: const WidgetStatePropertyAll(EdgeInsets.all(4)),
  backgroundColor: const WidgetStatePropertyAll(Colors.transparent),
  side: const WidgetStatePropertyAll(BorderSide.none),
  shape: WidgetStatePropertyAll(
    RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
  ),
  overlayColor: const WidgetStatePropertyAll(Color(0x22FFFFFF)),
  foregroundColor: WidgetStateProperty.resolveWith(
    (states) => states.contains(WidgetState.disabled)
        ? const Color(0x66FFFFFF)
        : AppColors.text,
  ),
);

class _QuickAction extends StatelessWidget {
  const _QuickAction(this.icon, this.label);

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 56,
        height: 56,
        decoration: const BoxDecoration(
          shape: BoxShape.circle,
          color: Color(0x24FFFFFF),
        ),
        child: Icon(icon, size: 24),
      ),
      const SizedBox(height: 8),
      FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(label, style: const TextStyle(fontSize: 13)),
      ),
    ],
  );
}

/// Income received less spending this month. Arrow, sign and words, so it never depends on colour alone.
class _ChangePill extends StatelessWidget {
  const _ChangePill({required this.change});

  final int change;

  @override
  Widget build(BuildContext context) {
    final up = change > 0;
    final amount = Money(change.abs()).format();
    final color = up ? const Color(0xFF7CF0B8) : const Color(0xFFFFB4B6);
    return Semantics(
      label: up
          ? '$amount more received than spent this month'
          : '$amount more spent than received this month',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: const ShapeDecoration(
          shape: StadiumBorder(),
          color: Color(0x40000000),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              up ? Icons.north_east : Icons.south_east,
              size: 16,
              color: color,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                '${up ? '+' : '-'}$amount this month',
                style: TextStyle(color: color, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
