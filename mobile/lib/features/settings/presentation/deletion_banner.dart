import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../profile/domain/profile_repository.dart';
import '../../profile/presentation/profile_providers.dart';

/// Shown while account deletion is pending. The account is read-only until the scheduled date.
class DeletionBanner extends ConsumerStatefulWidget {
  const DeletionBanner({super.key});

  @override
  ConsumerState<DeletionBanner> createState() => _DeletionBannerState();
}

class _DeletionBannerState extends ConsumerState<DeletionBanner> {
  bool _busy = false;

  Future<void> _cancel() async {
    setState(() => _busy = true);
    try {
      await ref.read(profileRepositoryProvider).cancelDeletion();
      ref.invalidate(profileProvider);
    } on ProfileFailure catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheduled = ref
        .watch(profileProvider)
        .asData
        ?.value
        ?.deletionScheduledFor;
    if (scheduled == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;

    return Card(
      color: scheme.errorContainer,
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Account deletion scheduled',
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(color: scheme.onErrorContainer),
            ),
            const SizedBox(height: 8),
            Text(
              'Everything will be permanently deleted on ${DateFormat.yMMMd().format(scheduled)}. '
              'Until then your account is read-only.',
              style: TextStyle(color: scheme.onErrorContainer),
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: _busy ? null : _cancel,
              child: _busy
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Cancel deletion'),
            ),
          ],
        ),
      ),
    );
  }
}
