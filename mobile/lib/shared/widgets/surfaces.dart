import 'package:flutter/material.dart';

import '../../app/design_tokens.dart';

/// A round icon holder, used for list leading icons and quick actions.
class IconBubble extends StatelessWidget {
  const IconBubble(
    this.icon, {
    super.key,
    this.color = AppColors.primary,
    this.background = const Color(0xFF222D26),
    this.size = 46,
    this.semanticLabel,
  });

  final IconData icon;
  final Color color;
  final Color background;
  final double size;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(shape: BoxShape.circle, color: background),
    child: Icon(
      icon,
      size: size * 0.48,
      color: color,
      semanticLabel: semanticLabel,
    ),
  );
}

/// A rounded panel with a faint green light in one corner, for the headline figure of a screen.
class GlowCard extends StatelessWidget {
  const GlowCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.glow = AppColors.forestDeep,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color glow;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    margin: const EdgeInsets.symmetric(vertical: AppSpace.xs),
    padding: padding,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(AppRadius.card),
      border: Border.all(color: AppColors.hairline),
      gradient: LinearGradient(
        begin: Alignment.topRight,
        end: Alignment.bottomLeft,
        colors: [glow, AppColors.card, AppColors.surface],
        stops: const [0, 0.55, 1],
      ),
    ),
    child: child,
  );
}

/// The outlined, glowing call-to-action used on the welcome and sign-in screens.
ButtonStyle glowButtonStyle() => ButtonStyle(
  minimumSize: const WidgetStatePropertyAll(Size.fromHeight(58)),
  shape: const WidgetStatePropertyAll(StadiumBorder()),
  foregroundColor: const WidgetStatePropertyAll(AppColors.text),
  backgroundColor: const WidgetStatePropertyAll(Colors.transparent),
  shadowColor: const WidgetStatePropertyAll(Colors.transparent),
  overlayColor: const WidgetStatePropertyAll(Color(0x3300C878)),
  side: const WidgetStatePropertyAll(BorderSide.none),
  backgroundBuilder: (context, states, child) => DecoratedBox(
    decoration: const ShapeDecoration(
      // The outline is part of the decoration: a button side would be painted underneath this fill.
      shape: StadiumBorder(
        side: BorderSide(color: AppColors.secondary, width: 1.4),
      ),
      gradient: RadialGradient(
        center: Alignment(0, 1.6),
        radius: 3.2,
        colors: [Color(0xFF0F6B3C), Color(0xFF07170E), Color(0xFF050706)],
        stops: [0, 0.55, 1],
      ),
    ),
    child: child,
  ),
);

/// A short fade-and-rise when content first appears. Skipped when the phone asks for reduced motion.
class Appear extends StatelessWidget {
  const Appear({super.key, required this.child, this.order = 0});

  final Widget child;
  final int order;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) return child;
    final delay = (order * 0.12).clamp(0.0, 0.6);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 420),
      curve: Interval(delay, 1, curve: Curves.easeOutCubic),
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, (1 - t) * 14),
          child: child,
        ),
      ),
      child: child,
    );
  }
}
