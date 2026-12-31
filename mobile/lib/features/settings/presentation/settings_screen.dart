import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/router_redirect.dart';
import '../../auth/domain/auth_repository.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../profile/domain/profile_repository.dart';
import '../../profile/presentation/profile_providers.dart';
import '../../outbox/presentation/outbox_providers.dart';
import '../../push/presentation/push_providers.dart';
import 'deletion_banner.dart';
import '../../../app/design_tokens.dart';
import '../../../shared/widgets/states.dart';
import '../../../shared/widgets/surfaces.dart';
import '../../../shared/widgets/safe_padding.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  bool _busy = false;

  void _toast(String message) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _signOut() async {
    // Entries saved on this phone but not sent yet would be lost to the next person who signs in, so they are
    // deleted on sign-out. Never do that without saying so.
    final waiting = ref.read(outboxControllerProvider).pending;
    if (waiting > 0) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Sign out and delete unsent entries?'),
          content: Text(
            '$waiting ${waiting == 1 ? 'entry has' : 'entries have'} not been sent yet. If you sign out now, '
            '${waiting == 1 ? 'it' : 'they'} will be deleted from this phone and never recorded.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Stay signed in'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
                foregroundColor: Theme.of(context).colorScheme.onError,
                minimumSize: const Size(0, 48),
              ),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Delete and sign out'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      await ref.read(outboxControllerProvider.notifier).clearForSignOut();
    }
    setState(() => _busy = true);
    try {
      // This phone must stop receiving the signed-out person's reminders (needs the session, so before sign-out).
      // Read both first: once the session ends the router leaves this screen and `ref` can no longer be used.
      final auth = ref.read(authRepositoryProvider);
      final push = ref.read(pushControllerProvider.notifier);
      await push.releaseForSignOut();
      await auth.signOut();
      // The router returns to the sign-in screen once the session ends.
    } on AuthFailure catch (e) {
      _toast(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteAccount() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete your account?'),
        content: const Text(
          'Your account becomes read-only for 30 days. You can cancel during that time. '
          'After 30 days all your accounts, transactions and history are permanently deleted and cannot be recovered.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep my account'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
              minimumSize: const Size(0, 48),
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete after 30 days'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busy = true);
    try {
      await ref.read(profileRepositoryProvider).requestDeletion();
      ref.invalidate(profileProvider);
    } on ProfileFailure catch (e) {
      _toast(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final profile = ref.watch(profileProvider).asData?.value;
    final email = ref.watch(authUserProvider).asData?.value?.email;
    final pending = profile?.isDeletionPending ?? false;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        leading: BackButton(onPressed: () => context.pop()),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          GlowCard(
            padding: const EdgeInsets.symmetric(
              vertical: 8,
            ).plusBottomInset(context),
            child: Material(
              type: MaterialType.transparency,
              child: ListTile(
                leading: const IconBubble(Icons.person_outline, size: 52),
                title: Text(
                  (profile?.fullName ?? '').isEmpty
                      ? 'Your account'
                      : profile!.fullName,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                subtitle: email == null ? null : Text(email),
              ),
            ),
          ),
          const SizedBox(height: 8),
          TileCard(
            child: ListTile(
              leading: const IconBubble(Icons.notifications_outlined),
              title: const Text('Reminder settings'),
              subtitle: const Text(
                'Bills, debts, goals, days ahead, quiet hours',
              ),
              onTap: () => context.push(Routes.notificationSettings),
            ),
          ),
          TileCard(
            child: ListTile(
              leading: const IconBubble(Icons.sms_outlined),
              title: const Text('Message capture'),
              subtitle: const Text('Add transactions from your money messages'),
              onTap: () => context.push(Routes.messageCapture),
            ),
          ),
          TileCard(
            child: ListTile(
              leading: const IconBubble(Icons.logout),
              title: const Text('Sign out'),
              enabled: !_busy,
              onTap: _signOut,
            ),
          ),
          const SizedBox(height: 16),
          if (pending)
            const DeletionBanner()
          else
            TileCard(
              child: ListTile(
                leading: const IconBubble(
                  Icons.delete_outline,
                  color: AppColors.error,
                ),
                title: Text(
                  'Delete account',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
                subtitle: const Text(
                  'Read-only for 30 days, then permanently deleted',
                ),
                enabled: !_busy,
                onTap: _deleteAccount,
              ),
            ),
        ],
      ),
    );
  }
}
