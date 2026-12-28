import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../app/router_redirect.dart';
import '../../../core/errors/data_failure.dart';
import '../../profile/presentation/profile_providers.dart';
import '../domain/app_notification.dart';
import 'notifications_providers.dart';
import '../../../app/design_tokens.dart';
import '../../../shared/widgets/finance_art.dart';
import '../../../shared/widgets/states.dart';
import '../../../shared/widgets/surfaces.dart';
import '../../../shared/widgets/safe_padding.dart';

/// Reminders for bills, debt payments and savings-goal dates. They are records kept by the database; nothing
/// here moves money.
class NotificationsScreen extends ConsumerStatefulWidget {
  const NotificationsScreen({super.key});

  @override
  ConsumerState<NotificationsScreen> createState() =>
      _NotificationsScreenState();
}

class _NotificationsScreenState extends ConsumerState<NotificationsScreen> {
  bool _busy = false;

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _open(AppNotification n) async {
    final readOnly = ref.read(readOnlyProvider);
    if (!n.isRead && !readOnly) {
      try {
        await ref.read(notificationsRepositoryProvider).markRead(n.id);
        ref.invalidate(notificationInboxProvider);
      } on DataFailure {
        // Opening the item matters more than marking it read.
      }
    }
    if (!mounted) return;
    switch (n.entityType) {
      case 'debt':
        context.push(Routes.debt(n.entityId));
      case 'savings_goal':
        context.push(Routes.goal(n.entityId));
      case 'budget_allocation':
        context.push(Routes.reports);
      default:
        context.push(Routes.bills);
    }
  }

  Future<void> _markAll() async {
    setState(() => _busy = true);
    try {
      await ref.read(notificationsRepositoryProvider).markAllRead();
      ref.invalidate(notificationInboxProvider);
    } on DataFailure catch (e) {
      _say(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final inbox = ref.watch(notificationInboxProvider);
    final readOnly = ref.watch(readOnlyProvider);
    final unread = inbox.asData?.value.unread ?? 0;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Reminders'),
        actions: [
          IconButton(
            tooltip: 'Reminder settings',
            icon: const Icon(Icons.tune),
            onPressed: () => context.push(Routes.notificationSettings),
          ),
        ],
      ),
      body: inbox.when(
        loading: () => const Center(
          child: CircularProgressIndicator(semanticsLabel: 'Loading reminders'),
        ),
        error: (_, _) => ErrorState(
          'Reminders could not be loaded.',
          onRetry: () => ref.invalidate(notificationInboxProvider),
        ),
        data: (o) => RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(notificationInboxProvider);
            try {
              await ref.read(notificationInboxProvider.future);
            } catch (_) {
              // The error state is shown by the screen itself.
            }
          },
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(16).plusBottomInset(context),
            children: [
              if (o.items.isEmpty)
                const EmptyState(
                  art: FinanceArtKind.shield,
                  'No reminders yet. When a bill, a debt payment or a savings goal date is coming up, '
                  'it will appear here. You can choose which ones and how many days ahead.',
                ),
              if (unread > 0)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: (_busy || readOnly) ? null : _markAll,
                    child: const Text('Mark all as read'),
                  ),
                ),
              for (final n in o.items)
                _NotificationTile(notification: n, onTap: () => _open(n)),
            ],
          ),
        ),
      ),
    );
  }
}

IconData _icon(NotificationKind kind) => switch (kind) {
  NotificationKind.billDue => Icons.receipt_long_outlined,
  NotificationKind.billOverdue => Icons.warning_amber_outlined,
  NotificationKind.debtDue => Icons.account_balance_outlined,
  NotificationKind.goalDue => Icons.savings_outlined,
  NotificationKind.budgetWarning => Icons.pie_chart_outline,
  NotificationKind.budgetOver => Icons.pie_chart,
  NotificationKind.incomeDue => Icons.south_west,
};

class _NotificationTile extends StatelessWidget {
  const _NotificationTile({required this.notification, required this.onTap});

  final AppNotification notification;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final n = notification;
    return Card(
      margin: const EdgeInsets.only(top: 8),
      child: ListTile(
        leading: IconBubble(
          _icon(n.kind),
          color: switch (n.kind) {
            NotificationKind.billOverdue ||
            NotificationKind.budgetOver => AppColors.error,
            NotificationKind.budgetWarning => AppColors.amber,
            _ => AppColors.primary,
          },
          semanticLabel: switch (n.kind) {
            NotificationKind.billDue => 'Bill',
            NotificationKind.billOverdue => 'Overdue bill',
            NotificationKind.debtDue => 'Debt',
            NotificationKind.goalDue => 'Savings goal',
            NotificationKind.budgetWarning => 'Budget nearly used',
            NotificationKind.budgetOver => 'Budget over',
            NotificationKind.incomeDue => 'Expected income',
          },
        ),
        title: Text(
          n.title,
          style: TextStyle(
            fontWeight: n.isRead ? FontWeight.normal : FontWeight.bold,
          ),
        ),
        subtitle: Text(
          '${n.body}\n${n.isRead ? '' : 'Unread, '}${DateFormat.MMMd().format(n.createdAt)}',
        ),
        isThreeLine: true,
        trailing: n.isRead
            ? null
            : const Icon(Icons.circle, size: 10, color: AppColors.primary),
        onTap: onTap,
      ),
    );
  }
}
