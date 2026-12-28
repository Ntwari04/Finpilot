import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/router_redirect.dart';
import '../../outbox/presentation/pending_widgets.dart';
import '../../profile/presentation/profile_providers.dart';
import '../../../shared/widgets/safe_padding.dart';
import 'account_tile.dart';
import 'accounts_providers.dart';

class AccountsTab extends ConsumerWidget {
  const AccountsTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => Column(
    children: [
      const PendingSyncBanner(),
      Expanded(child: _buildList(context, ref)),
    ],
  );

  Widget _buildList(BuildContext context, WidgetRef ref) {
    final accounts = ref.watch(accountsProvider);
    final readOnly = ref.watch(readOnlyProvider);

    return accounts.when(
      loading: () => const Center(
        child: CircularProgressIndicator(semanticsLabel: 'Loading accounts'),
      ),
      error: (_, _) => Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Accounts could not be loaded.'),
            const SizedBox(height: 12),
            FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size(160, 48)),
              onPressed: () => ref.invalidate(accountsProvider),
              child: const Text('Try again'),
            ),
          ],
        ),
      ),
      data: (list) {
        if (list.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Add the places your money lives: a bank account, mobile money, cash or savings.',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(200, 48),
                    ),
                    onPressed: readOnly
                        ? null
                        : () => context.push(Routes.accountNew),
                    child: const Text('Add your first account'),
                  ),
                ],
              ),
            ),
          );
        }
        return RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(accountsProvider);
            try {
              await ref.read(accountsProvider.future);
            } catch (_) {
              // The screen shows the error state itself; the refresh gesture just ends.
            }
          },
          child: ListView.builder(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(
              16,
              8,
              16,
              96,
            ).plusBottomInset(context),
            itemCount: list.length,
            itemBuilder: (context, i) => Card(
              child: AccountTile(
                account: list[i],
                onTap: () => context.push(Routes.accountDetail(list[i].id)),
              ),
            ),
          ),
        );
      },
    );
  }
}
