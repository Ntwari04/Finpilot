import 'package:flutter/material.dart';

/// A label on the left and its value on the right. Unlike a plain spaced-out [Row], both sides wrap
/// instead of overflowing when the phone's text size is large.
class LabelValueRow extends StatelessWidget {
  const LabelValueRow({required this.children, super.key});

  /// Exactly two widgets: the label, then the value.
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: children[0]),
        const SizedBox(width: 12),
        Flexible(
          child: Align(alignment: Alignment.centerRight, child: children[1]),
        ),
      ],
    );
  }
}
