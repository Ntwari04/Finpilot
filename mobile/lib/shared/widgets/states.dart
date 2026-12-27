import 'package:flutter/material.dart';

import '../../app/design_tokens.dart';
import 'finance_art.dart';
import 'surfaces.dart';

/// What a list shows when it has nothing yet: artwork above the explanation.
class EmptyState extends StatelessWidget {
  const EmptyState(this.message, {super.key, this.art = FinanceArtKind.coins});

  final String message;
  final FinanceArtKind art;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 8),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(height: 150, child: FinanceArt(art)),
        const SizedBox(height: 16),
        Text(
          message,
          textAlign: TextAlign.center,
          style: Theme.of(
            context,
          ).textTheme.bodyMedium?.copyWith(color: AppColors.textMuted),
        ),
      ],
    ),
  );
}

/// A load that failed, with a way to try again.
class ErrorState extends StatelessWidget {
  const ErrorState(this.message, {super.key, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const IconBubble(
            Icons.cloud_off_outlined,
            color: AppColors.error,
            size: 64,
          ),
          const SizedBox(height: 16),
          Text(message, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(160, 48)),
            onPressed: onRetry,
            child: const Text('Try again'),
          ),
        ],
      ),
    ),
  );
}

/// The title above a group of items.
class SectionHeader extends StatelessWidget {
  const SectionHeader(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 20, 4, 6),
    child: Semantics(
      header: true,
      child: Text(text, style: Theme.of(context).textTheme.titleMedium),
    ),
  );
}

/// One or more list rows on their own card.
class TileCard extends StatelessWidget {
  const TileCard({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.symmetric(vertical: 4),
    clipBehavior: Clip.antiAlias,
    child: child,
  );
}

/// A short status in a tinted capsule. The words carry the meaning; the colour only supports them.
class StatusPill extends StatelessWidget {
  const StatusPill(this.text, {super.key, this.color = AppColors.primary});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: ShapeDecoration(
      shape: const StadiumBorder(),
      color: color.withValues(alpha: 0.16),
    ),
    child: Text(
      text,
      style: Theme.of(context).textTheme.labelMedium?.copyWith(
        color: color,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}
