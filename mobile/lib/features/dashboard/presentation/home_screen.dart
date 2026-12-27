import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/design_tokens.dart';
import '../../../app/router_redirect.dart';
import '../../../shared/widgets/surfaces.dart';
import '../../accounts/presentation/accounts_tab.dart';
import '../../budgets/presentation/plan_tab.dart';
import '../../notifications/presentation/notifications_providers.dart';
import '../../profile/presentation/profile_providers.dart';
import '../../transactions/presentation/activity_tab.dart';
import 'overview_tab.dart';

/// The signed-in shell: Overview, Accounts and Activity. Plans, goals and the AI Manager are added when
/// they exist, so no unfinished module is shown.
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  int _index = 0;

  static const _titles = ['FinPilot', 'Accounts', 'Activity', 'Plan'];

  void _explainReadOnly() {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Your account is read-only while deletion is pending. Cancel the deletion to make changes.',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final readOnly = ref.watch(readOnlyProvider);
    final unread = ref.watch(unreadNotificationsProvider);
    final name = (ref.watch(profileProvider).asData?.value?.fullName ?? '')
        .trim();
    final onOverview = _index == 0;

    Widget? fab;
    if (_index == 1) {
      fab = FloatingActionButton.extended(
        onPressed: readOnly
            ? _explainReadOnly
            : () => context.push(Routes.accountNew),
        icon: const Icon(Icons.add),
        label: const Text('Add account'),
      );
    } else if (_index == 2) {
      fab = FloatingActionButton.extended(
        onPressed: readOnly
            ? _explainReadOnly
            : () => context.push(Routes.transactionNew()),
        icon: const Icon(Icons.add),
        label: const Text('Add transaction'),
      );
    } else if (_index == 3) {
      fab = const PlanFab();
    }

    return Scaffold(
      appBar: AppBar(
        centerTitle: !onOverview,
        toolbarHeight: onOverview
            ? MediaQuery.textScalerOf(context).scale(72).clamp(72.0, 120.0)
            : null,
        title: onOverview ? _WelcomeHeader(name: name) : Text(_titles[_index]),
        actions: [
          IconButton.filledTonal(
            style: _headerButton,
            tooltip: unread > 0 ? 'Reminders, $unread unread' : 'Reminders',
            icon: Badge(
              isLabelVisible: unread > 0,
              label: Text('$unread'),
              child: const Icon(Icons.notifications_outlined),
            ),
            onPressed: () => context.push(Routes.notifications),
          ),
          const SizedBox(width: 6),
          IconButton.filledTonal(
            style: _headerButton,
            tooltip: 'Settings',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => context.push(Routes.settings),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: IndexedStack(
        index: _index,
        children: [
          OverviewTab(onSeeActivity: () => setState(() => _index = 2)),
          const AccountsTab(),
          const ActivityTab(),
          const PlanTab(),
        ],
      ),
      floatingActionButton: fab,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home),
            label: 'Overview',
          ),
          NavigationDestination(
            icon: Icon(Icons.account_balance_wallet_outlined),
            selectedIcon: Icon(Icons.account_balance_wallet),
            label: 'Accounts',
          ),
          NavigationDestination(
            icon: Icon(Icons.receipt_long_outlined),
            selectedIcon: Icon(Icons.receipt_long),
            label: 'Activity',
          ),
          NavigationDestination(
            icon: Icon(Icons.pie_chart_outline),
            selectedIcon: Icon(Icons.pie_chart),
            label: 'Plan',
          ),
        ],
      ),
    );
  }
}

final _headerButton = IconButton.styleFrom(
  backgroundColor: const Color(0x1FFFFFFF),
  foregroundColor: AppColors.text,
);

/// Initials and a greeting, in place of a page title on the Overview tab.
class _WelcomeHeader extends StatelessWidget {
  const _WelcomeHeader({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final initials = name
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .take(2)
        .map((w) => w.characters.first.toUpperCase())
        .join();
    return Row(
      children: [
        if (initials.isEmpty)
          const IconBubble(Icons.person_outline, size: 44)
        else
          ExcludeSemantics(
            child: CircleAvatar(
              radius: 22,
              backgroundColor: AppColors.mutedGreen,
              child: Text(initials, style: theme.textTheme.titleMedium),
            ),
          ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                name.isEmpty ? 'Welcome to FinPilot' : 'Welcome back',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: AppColors.textMuted,
                ),
              ),
              if (name.isNotEmpty)
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium,
                ),
            ],
          ),
        ),
      ],
    );
  }
}
