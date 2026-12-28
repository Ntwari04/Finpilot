import 'package:flutter/widgets.dart';

/// A scroll view given its own padding no longer makes room for the iPhone home indicator (or Android's gesture
/// bar) by itself. This adds that space to the bottom; it is zero where a SafeArea or bottom bar already did.
extension SafeScrollPadding on EdgeInsets {
  EdgeInsets plusBottomInset(BuildContext context) =>
      copyWith(bottom: bottom + MediaQuery.paddingOf(context).bottom);
}
