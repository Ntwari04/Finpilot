import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// The iOS number keypad has no Done key, so on iOS a drag or a tap on empty space puts the keyboard away.
/// Android keeps its own back gesture and keyboard button and is left as it was.
class AppScrollBehavior extends MaterialScrollBehavior {
  const AppScrollBehavior();

  @override
  ScrollViewKeyboardDismissBehavior getKeyboardDismissBehavior(
    BuildContext context,
  ) => defaultTargetPlatform == TargetPlatform.iOS
      ? ScrollViewKeyboardDismissBehavior.onDrag
      : super.getKeyboardDismissBehavior(context);
}

class TapToDismissKeyboard extends StatelessWidget {
  const TapToDismissKeyboard({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (defaultTargetPlatform != TargetPlatform.iOS) return child;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
      child: child,
    );
  }
}
