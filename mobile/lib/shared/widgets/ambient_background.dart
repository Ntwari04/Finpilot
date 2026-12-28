import 'package:flutter/cupertino.dart';

import '../../app/design_tokens.dart';

/// The near-black page with a soft green light from the top, behind every screen.
class AmbientBackground extends StatelessWidget {
  const AmbientBackground({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(color: AppColors.background),
      child: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(0, -1.1),
            radius: 1.25,
            colors: [Color(0xFF16532F), Color(0x00050706)],
            stops: [0, 0.75],
          ),
        ),
        child: child,
      ),
    );
  }
}

/// Gives each route its own opaque ambient background and a short fade-and-rise, so transparent scaffolds never
/// show the page underneath.
class AmbientPageTransitionsBuilder extends PageTransitionsBuilder {
  const AmbientPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final curved = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
    );
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween(
          begin: const Offset(0, 0.03),
          end: Offset.zero,
        ).animate(curved),
        child: AmbientBackground(child: child),
      ),
    );
  }
}

/// The same background with the native iOS transition, which carries the swipe-from-the-edge back gesture.
class AmbientCupertinoTransitionsBuilder
    extends CupertinoPageTransitionsBuilder {
  const AmbientCupertinoTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => super.buildTransitions<T>(
    route,
    context,
    animation,
    secondaryAnimation,
    AmbientBackground(child: child),
  );
}
