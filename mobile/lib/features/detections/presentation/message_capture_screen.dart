import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../app/router_redirect.dart';
import '../../../core/errors/data_failure.dart';
import '../../../shared/widgets/safe_padding.dart';
import '../../../shared/widgets/states.dart';
import '../../accounts/domain/account.dart';
import '../../accounts/presentation/accounts_providers.dart';
import '../../profile/presentation/profile_providers.dart';
import '../domain/detected_transaction.dart';
import 'detections_providers.dart';

/// Sets up forwarding money messages from the phone. The key is shown once, straight after it is made.
class MessageCaptureScreen extends ConsumerStatefulWidget {
  const MessageCaptureScreen({super.key});

  @override
  ConsumerState<MessageCaptureScreen> createState() =>
      _MessageCaptureScreenState();
}

class _MessageCaptureScreenState extends ConsumerState<MessageCaptureScreen> {
  String? _newKey;
  bool _busy = false;

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _copy(String value, String what) async {
    await Clipboard.setData(ClipboardData(text: value));
    _say('$what copied.');
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
      ref.invalidate(messageKeyProvider);
    } on DataFailure catch (e) {
      _say(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _create() => _run(() async {
    final key = await ref.read(detectionsRepositoryProvider).createKey();
    if (mounted) setState(() => _newKey = key);
  });

  Future<void> _turnOff() => _run(() async {
    await ref.read(detectionsRepositoryProvider).revokeKey();
    if (mounted) setState(() => _newKey = null);
  });

  Future<void> _setAutoAdd(DetectionSource source, bool on) async {
    if (!on) {
      return _run(
        () => ref.read(detectionsRepositoryProvider).setAutoAdd(source, null),
      );
    }
    ref.invalidate(accountsProvider);
    final List<Account> accounts;
    try {
      accounts = await ref.read(accountsProvider.future);
    } catch (_) {
      _say('Your accounts could not be loaded. Try again.');
      return;
    }
    if (!mounted) return;
    if (accounts.isEmpty) {
      _say('Add an account first.');
      return;
    }
    final account = await showDialog<Account>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text('Which account are ${source.label} messages about?'),
        children: [
          for (final a in [
            ...accounts.where((a) => a.type == source.accountType),
            ...accounts.where((a) => a.type != source.accountType),
          ])
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(a),
              child: Text(a.name),
            ),
        ],
      ),
    );
    if (account == null) return;
    await _run(
      () =>
          ref.read(detectionsRepositoryProvider).setAutoAdd(source, account.id),
    );
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(messageKeyProvider);
    final readOnly = ref.watch(readOnlyProvider);
    final endpoint = ref.watch(messageEndpointProvider);
    final theme = Theme.of(context);

    Widget copyRow(String label, String value) => Card(
      child: ListTile(
        title: Text(label),
        subtitle: Text(value),
        trailing: IconButton(
          tooltip: 'Copy $label',
          icon: const Icon(Icons.copy),
          onPressed: () => _copy(value, label),
        ),
      ),
    );

    String when(DateTime d) => DateFormat.MMMd().add_jm().format(d);
    final accounts = ref.watch(accountsProvider).asData?.value ?? const [];
    String accountName(String id) =>
        accounts.where((a) => a.id == id).firstOrNull?.name ?? 'your account';

    List<Widget> body(MessageKeyStatus s) {
      if (!s.enabled) {
        return const [
          Text('Message capture is switched off on the server for now.'),
        ];
      }
      final hasKey = s.createdAt != null;
      return [
        if (hasKey)
          Text(
            s.lastUsedAt == null
                ? 'A key was made on ${when(s.createdAt!)}. No message has arrived yet.'
                : 'On. The last message arrived on ${when(s.lastUsedAt!)}.',
          ),
        if (_newKey != null) ...[
          const SizedBox(height: 12),
          const Text(
            'Copy the key into your shortcut now. It is shown only this once, and anyone who has it can add '
            'waiting items to your list.',
          ),
          copyRow('Key', _newKey!),
        ],
        const SizedBox(height: 12),
        FilledButton(
          onPressed: (_busy || readOnly) ? null : _create,
          child: Text(hasKey ? 'Replace the key' : 'Create a key'),
        ),
        if (hasKey)
          TextButton(
            onPressed: _busy ? null : _turnOff,
            child: const Text('Turn off capture'),
          ),
        if (hasKey) ...[
          const SizedBox(height: 24),
          Semantics(
            header: true,
            child: Text(
              'Add automatically',
              style: theme.textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'New payments go straight into the account you choose and change its balance. Older ones, and ones that '
            'match something you typed in, still wait. Anyone who texts you a convincing payment message could add an '
            'entry, so check Activity now and then.',
          ),
          for (final (source, title) in const [
            (DetectionSource.mMoney, 'M-Money messages'),
            (DetectionSource.bk, 'BK account messages'),
            (DetectionSource.bkCard, 'BK card alerts'),
          ])
            Card(
              child: SwitchListTile(
                title: Text(title),
                subtitle: Text(
                  s.autoAdd[source] == null
                      ? 'You check each one first'
                      : 'Added to ${accountName(s.autoAdd[source]!)}',
                ),
                value: s.autoAdd[source] != null,
                onChanged: (_busy || readOnly)
                    ? null
                    : (on) => _setAutoAdd(source, on),
              ),
            ),
          const Text(
            'Money arriving at BK always waits, because it is often your own. Record a card payment as a transfer.',
          ),
        ],
        const SizedBox(height: 24),
        Semantics(
          header: true,
          child: Text(
            'Set up on your iPhone',
            style: theme.textTheme.titleMedium,
          ),
        ),
        const SizedBox(height: 8),
        const Text(
          '1. In Shortcuts, open Automation and add one for Message, "contains" RWF, run immediately.\n'
          '2. Add the action "Get Contents of URL" and paste the address below.\n'
          '3. Set Method to POST.\n'
          '4. Add a header named x-message-key with your key as its value.\n'
          '5. Set Request Body to JSON and add a text field named text, holding the message (Shortcut Input, with Type set to Message).\n'
          '6. Add "Show Notification" with the result, so you can see what happened while testing.',
        ),
        const SizedBox(height: 12),
        copyRow('Address', endpoint),
      ];
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Message capture')),
      body: ListView(
        padding: const EdgeInsets.all(16).plusBottomInset(context),
        children: [
          const Text(
            'Your phone can send money messages to FinPilot. Each one waits for you to check it, unless you switch '
            'on automatic adding below. Only the amount, direction, name, time and transaction number are kept, '
            'never the message.',
          ),
          const SizedBox(height: 8),
          const Text(
            'Understood: M-Money payments, money sent and received, loan repayments, BK account debits and BK card '
            'alerts. Other messages are ignored.',
          ),
          const SizedBox(height: 16),
          ...status.when(
            loading: () => const [
              Center(
                child: CircularProgressIndicator(semanticsLabel: 'Loading'),
              ),
            ],
            error: (_, _) => [
              ErrorState(
                'Message capture could not be loaded.',
                onRetry: () => ref.invalidate(messageKeyProvider),
              ),
            ],
            data: body,
          ),
          const SizedBox(height: 12),
          TextButton(
            onPressed: () => context.push(Routes.detected),
            child: const Text('See waiting transactions'),
          ),
        ],
      ),
    );
  }
}
