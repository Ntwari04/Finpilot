import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/router_redirect.dart';
import '../../profile/presentation/profile_providers.dart';
import '../../settings/presentation/deletion_banner.dart';

/// Placeholder home. Accounts, transactions and budgets arrive in later phases; this screen only shows
/// what is true today so no unfinished module is exposed.
class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = ref.watch(profileProvider).asData?.value;
    final name = (profile?.fullName ?? '').trim();
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('FinPilot'),
        actions: [
          IconButton(
            tooltip: 'Settings',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => context.push(Routes.settings),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (profile?.deletionScheduledFor != null) const DeletionBanner(),
          Text(
            name.isEmpty ? 'Welcome' : 'Welcome, $name',
            style: theme.textTheme.headlineSmall,
          ),
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Your workspace is ready',
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Adding accounts and recording transactions is the next thing we are building. '
                    'Your sign-in and privacy settings already work.',
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
