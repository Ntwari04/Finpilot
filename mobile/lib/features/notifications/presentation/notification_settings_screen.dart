import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/errors/data_failure.dart';
import '../../auth/presentation/auth_scaffold.dart';
import '../../profile/presentation/profile_providers.dart';
import '../domain/app_notification.dart';
import '../../push/presentation/push_providers.dart';
import '../../../shared/widgets/safe_padding.dart';
import 'notifications_providers.dart';

/// Which reminders to create, how many days ahead, and quiet hours.
class NotificationSettingsScreen extends ConsumerWidget {
  const NotificationSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final prefs = ref.watch(notificationPreferencesProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Reminder settings')),
      body: prefs.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Settings could not be loaded.'),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () =>
                    ref.invalidate(notificationPreferencesProvider),
                child: const Text('Try again'),
              ),
            ],
          ),
        ),
        data: (p) => _Settings(initial: p),
      ),
    );
  }
}

class _Settings extends ConsumerStatefulWidget {
  const _Settings({required this.initial});

  final NotificationPreferences initial;

  @override
  ConsumerState<_Settings> createState() => _SettingsState();
}

class _SettingsState extends ConsumerState<_Settings> {
  late NotificationPreferences _p = widget.initial;
  bool _busy = false;
  String? _error;

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(notificationsRepositoryProvider).savePreferences(_p);
      ref.invalidate(notificationPreferencesProvider);
      ref.invalidate(notificationInboxProvider);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Settings saved.')));
      }
    } on DataFailure catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  TimeOfDay _time(String hhmm) {
    final parts = hhmm.split(':');
    return TimeOfDay(hour: int.parse(parts[0]), minute: int.parse(parts[1]));
  }

  String _fmt(TimeOfDay t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  Future<void> _pick({required bool start}) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _time(start ? _p.quietStart : _p.quietEnd),
    );
    if (picked == null) return;
    setState(
      () => _p = start
          ? _p.copyWith(quietStart: _fmt(picked))
          : _p.copyWith(quietEnd: _fmt(picked)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final readOnly = ref.watch(readOnlyProvider);
    final locked = _busy || readOnly;
    final sameTimes = _p.quietStart == _p.quietEnd;

    return ListView(
      padding: const EdgeInsets.all(16).plusBottomInset(context),
      children: [
        const _PushSection(),
        const Divider(height: 32),
        SwitchListTile(
          title: const Text('Bills'),
          subtitle: const Text('Bills coming up, and bills that are overdue'),
          value: _p.billsEnabled,
          onChanged: locked
              ? null
              : (v) => setState(() => _p = _p.copyWith(billsEnabled: v)),
        ),
        SwitchListTile(
          title: const Text('Debt payments'),
          subtitle: const Text('When a payment is coming up on a debt'),
          value: _p.debtsEnabled,
          onChanged: locked
              ? null
              : (v) => setState(() => _p = _p.copyWith(debtsEnabled: v)),
        ),
        SwitchListTile(
          title: const Text('Savings goal dates'),
          subtitle: const Text('When a goal\'s target date is coming up'),
          value: _p.goalsEnabled,
          onChanged: locked
              ? null
              : (v) => setState(() => _p = _p.copyWith(goalsEnabled: v)),
        ),
        SwitchListTile(
          title: const Text('Budgets'),
          subtitle: const Text(
            'When a category has used 80% of its plan, and when it goes over',
          ),
          value: _p.budgetsEnabled,
          onChanged: locked
              ? null
              : (v) => setState(() => _p = _p.copyWith(budgetsEnabled: v)),
        ),
        SwitchListTile(
          title: const Text('Expected income'),
          subtitle: const Text(
            'When regular income is due. It is a forecast, not money received',
          ),
          value: _p.incomeEnabled,
          onChanged: locked
              ? null
              : (v) => setState(() => _p = _p.copyWith(incomeEnabled: v)),
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<int>(
          isExpanded: true,
          initialValue: _p.leadDays,
          decoration: const InputDecoration(labelText: 'Remind me'),
          items: [
            for (var d = 0; d <= 14; d++)
              DropdownMenuItem(
                value: d,
                child: Text(
                  d == 0
                      ? 'On the day'
                      : (d == 1 ? '1 day before' : '$d days before'),
                ),
              ),
          ],
          onChanged: locked
              ? null
              : (v) => setState(() => _p = _p.copyWith(leadDays: v)),
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          title: const Text('Quiet hours'),
          subtitle: const Text(
            'Reminders still appear in the app. Push messages wait until quiet hours end.',
          ),
          value: _p.quietHoursEnabled,
          onChanged: locked
              ? null
              : (v) => setState(() => _p = _p.copyWith(quietHoursEnabled: v)),
        ),
        if (_p.quietHoursEnabled)
          Row(
            children: [
              Expanded(
                child: ListTile(
                  title: const Text('From'),
                  subtitle: Text(_p.quietStart),
                  onTap: locked ? null : () => _pick(start: true),
                ),
              ),
              Expanded(
                child: ListTile(
                  title: const Text('Until'),
                  subtitle: Text(_p.quietEnd),
                  onTap: locked ? null : () => _pick(start: false),
                ),
              ),
            ],
          ),
        if (_p.quietHoursEnabled && sameTimes)
          const FormErrorText(
            'Quiet hours must start and end at different times.',
          ),
        if (_error != null) FormErrorText(_error!),
        const SizedBox(height: 16),
        FilledButton(
          style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
          onPressed: (locked || (_p.quietHoursEnabled && sameTimes))
              ? null
              : _save,
          child: const Text('Save settings'),
        ),
      ],
    );
  }
}

/// Push messages on this phone. Honest about the cases where they cannot work.
class _PushSection extends ConsumerWidget {
  const _PushSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final push = ref.watch(pushControllerProvider);
    final readOnly = ref.watch(readOnlyProvider);
    final controller = ref.read(pushControllerProvider.notifier);

    if (!push.isAvailable) {
      return const ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(Icons.notifications_off_outlined),
        title: Text('Push messages are not set up yet'),
        subtitle: Text(
          'Reminders appear in the app when you open it. They are not sent to your phone yet.',
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Push messages on this phone'),
          subtitle: const Text(
            'A message says that a reminder is waiting. It never shows amounts or names; open the app to see them.',
          ),
          value: push.enabled,
          onChanged: (push.busy || readOnly)
              ? null
              : (on) => on ? controller.enable() : controller.disable(),
        ),
        if (push.permissionDenied)
          const FormErrorText(
            'Messages are blocked for FinPilot. Allow notifications in the phone settings, then try again.',
          ),
        if (push.error != null) FormErrorText(push.error!),
      ],
    );
  }
}
