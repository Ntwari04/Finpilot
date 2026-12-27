import 'package:flutter/material.dart';

import '../money/money.dart';

/// An amount with an explicit sign, coloured by direction. The sign is also in the text, so meaning never
/// depends on colour alone, and screen readers get a spoken label.
class SignedAmountText extends StatelessWidget {
  const SignedAmountText(this.amount, {super.key, this.style});

  final Money amount;
  final TextStyle? style;

  static String format(Money amount) =>
      amount.isNegative ? amount.format() : '+${amount.format()}';

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Money out is ordinary, not an error: the minus sign carries the direction.
    final color = amount.isNegative ? scheme.onSurface : scheme.primary;
    final spoken = amount.amount == 0
        ? amount.format()
        : '${amount.isNegative ? 'minus' : 'plus'} ${Money(amount.amount.abs()).format()}';
    return Semantics(
      label: spoken,
      excludeSemantics: true,
      child: Text(
        format(amount),
        style: (style ?? const TextStyle()).copyWith(
          color: color,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
