import 'package:finpilot/core/errors/data_failure.dart';
import 'package:finpilot/features/accounts/domain/account.dart';
import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/outbox/domain/outbox_item.dart';
import 'package:finpilot/features/outbox/presentation/outbox_providers.dart';
import 'package:finpilot/features/profile/domain/profile_repository.dart';
import 'package:finpilot/features/transactions/domain/ledger.dart';
import 'package:finpilot/features/transactions/presentation/transactions_providers.dart';
import 'package:finpilot/shared/money/money.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fake_ledger.dart';
import '../../support/fakes.dart';
import '../../support/pump_app.dart';

const _user = AuthUser(id: 'user-1', email: 'aline@example.rw');

FakeProfileRepository _onboarded({DateTime? deletion}) => FakeProfileRepository(
  profile: Profile(
    id: 'user-1',
    fullName: 'Aline Uwase',
    onboardingCompleted: true,
    deletionScheduledFor: deletion,
  ),
);

OutboxItem _saved(
  String id,
  String accountId, {
  String user = 'user-1',
  int amount = 700,
  String note = 'Saved earlier',
  OutboxState state = OutboxState.queued,
  String? message,
}) => OutboxItem.post(
  id: id,
  userId: user,
  accountId: accountId,
  amount: Money(amount),
  type: TransactionType.expense,
  date: DateTime.utc(2026, 11, 30, 10),
  createdAt: DateTime.utc(2026, 12, 1, 9),
  description: note,
).copyWith(state: state, message: message);

/// A signed-in user with Bank (RWF 100,000) and Cash (RWF 0).
Future<({LedgerFixture f, String bankId, String cashId})> _start(
  WidgetTester tester, {
  FakeProfileRepository? profile,
  List<OutboxItem> Function(String bankId, String cashId)? preload,
  bool recovered = false,
}) async {
  final f = LedgerFixture();
  final bankId = f.ledger.addAccount('Bank', opening: 100000);
  final cashId = f.ledger.addAccount('Cash', type: AccountType.cash);
  if (preload != null) await f.outboxStore.save(preload(bankId, cashId));
  f.outboxStore.recoveredNext = recovered;
  await pumpApp(
    tester,
    auth: FakeAuthRepository(initialUser: _user),
    profile: profile ?? _onboarded(),
    ledger: f,
  );
  return (f: f, bankId: bankId, cashId: cashId);
}

Future<void> _saveTransaction(
  WidgetTester tester, {
  String amount = '3,000',
  String note = 'Lunch',
}) async {
  await openTab(tester, 'Activity');
  await tester.tap(
    find.widgetWithText(FloatingActionButton, 'Add transaction'),
  );
  await tester.pumpAndSettle();
  await tester.enterText(field('Amount (RWF)'), amount);
  await tester.enterText(field('Note (optional)'), note);
  await tester.tap(find.widgetWithText(FilledButton, 'Save transaction'));
  await tester.pumpAndSettle();
}

Future<void> _openOutbox(WidgetTester tester) async {
  await tester.tap(find.text('View').first);
  await tester.pumpAndSettle();
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

OutboxController _controller(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(Scaffold).first),
).read(outboxControllerProvider.notifier);

void main() {
  group('saving while offline', () {
    testWidgets(
      'with no connection the entry is saved on the phone without even trying the server',
      (tester) async {
        final r = await _start(tester);
        r.f.connectivity.online = false;

        await _saveTransaction(tester);

        expect(
          r.f.ledger.postCalls,
          isEmpty,
          reason: 'known offline, so no request is attempted',
        );
        expect(find.text(kSavedOfflineMessage), findsOneWidget);
        expect(
          find.text('Save transaction'),
          findsNothing,
          reason: 'the form closed',
        );
        expect(r.f.outboxStore.saved, hasLength(1));
        final item = r.f.outboxStore.saved.single;
        expect(item.userId, 'user-1');
        expect(item.accountId, r.bankId);
        expect(item.amount, const Money(3000));
        expect(item.type, TransactionType.expense);
        expect(item.description, 'Lunch');
        expect(item.state, OutboxState.queued);
      },
    );

    testWidgets(
      'a connection that drops during the request also saves it, under the same operation id',
      (tester) async {
        final r = await _start(tester);
        r.f.ledger.failWrites = true;

        await _saveTransaction(tester);

        expect(r.f.ledger.postCalls, hasLength(1), reason: 'it did try');
        expect(find.text(kSavedOfflineMessage), findsOneWidget);
        expect(
          r.f.outboxStore.saved.single.id,
          r.f.ledger.postCalls.single.operationId,
        );
      },
    );

    testWidgets(
      'a refusal from the server is shown on the form and is not queued',
      (tester) async {
        final r = await _start(tester);
        r.f.ledger.nextWriteFailure = const DataFailure(
          DataFailureCode.conflict,
          'That account is archived.',
        );

        await _saveTransaction(tester);

        expect(find.text('That account is archived.'), findsOneWidget);
        expect(
          find.text('Save transaction'),
          findsOneWidget,
          reason: 'the form stays open',
        );
        expect(r.f.outboxStore.saved, isEmpty);
      },
    );

    testWidgets(
      'if the phone cannot store it, the form says so and stays open',
      (tester) async {
        final r = await _start(tester);
        r.f.connectivity.online = false;
        r.f.outboxStore.failSave = true;

        await _saveTransaction(tester);

        expect(
          find.textContaining('could not be saved on your phone'),
          findsOneWidget,
        );
        expect(find.text('Save transaction'), findsOneWidget);
        expect(r.f.outboxStore.saved, isEmpty);
      },
    );

    testWidgets('a transfer can be saved offline too', (tester) async {
      final r = await _start(tester);
      r.f.connectivity.online = false;

      await tester.tap(find.widgetWithText(OutlinedButton, 'Transfer'));
      await tester.pumpAndSettle();
      await tester.enterText(field('Amount (RWF)'), '2,000');
      await tester.tap(find.widgetWithText(FilledButton, 'Transfer'));
      await tester.pumpAndSettle();

      expect(find.text(kSavedOfflineMessage), findsOneWidget);
      final item = r.f.outboxStore.saved.single;
      expect(item.kind, OutboxKind.transfer);
      expect(item.accountId, r.bankId);
      expect(item.toAccountId, r.cashId);
      expect(item.amount, const Money(2000));
      expect(r.f.transactions.transferCalls, isEmpty);
    });
  });

  group('what the person sees while entries wait', () {
    testWidgets(
      'the overview says how many are waiting and that balances do not include them',
      (tester) async {
        await _start(
          tester,
          preload: (bank, _) => [
            _saved('1', bank),
            _saved('2', bank, note: 'Second'),
          ],
        );

        expect(find.text('2 entries are waiting to be sent'), findsOneWidget);
        expect(find.text('Balances do not include them yet.'), findsOneWidget);
        expect(
          find.textContaining('sent automatically when you are back online'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'a single entry uses the singular, and balances really are unchanged',
      (tester) async {
        final r = await _start(
          tester,
          preload: (bank, _) => [_saved('1', bank, amount: 5000)],
        );

        expect(find.text('1 entry is waiting to be sent'), findsOneWidget);
        expect(find.text('Balances do not include it yet.'), findsOneWidget);
        await openTab(tester, 'Accounts');
        expect(
          find.text('RWF 100,000'),
          findsOneWidget,
          reason: 'the server balance, without the unsent -5,000',
        );
        expect(find.text('Waiting to be sent'), findsNothing);
        expect(r.f.ledger.balanceOf(r.bankId), 100000);
      },
    );

    testWidgets('the accounts tab shows the same notice', (tester) async {
      await _start(tester, preload: (bank, _) => [_saved('1', bank)]);
      await openTab(tester, 'Accounts');
      expect(find.text('1 entry is waiting to be sent'), findsOneWidget);
    });

    testWidgets(
      'the activity list shows unsent entries first, marked "Not sent yet", with their effect',
      (tester) async {
        final r = await _start(
          tester,
          preload: (bank, _) => [
            _saved('1', bank, amount: 5000, note: 'Taxi home'),
          ],
        );
        r.f.ledger.seedEntry(
          r.bankId,
          TransactionType.income,
          100,
          DateTime(2026, 11, 1),
          description: 'Old salary',
        );
        // The activity list was already loaded at start-up, so refresh it to see the entry just added.
        ProviderScope.containerOf(
          tester.element(find.byType(Scaffold).first),
        ).invalidate(activityProvider);
        await tester.pumpAndSettle();

        await openTab(tester, 'Activity');

        expect(find.text('Not sent yet'), findsOneWidget);
        expect(find.text('Taxi home'), findsOneWidget);
        expect(find.text('-RWF 5,000'), findsOneWidget);
        final taxi = tester.getTopLeft(find.text('Taxi home')).dy;
        final salary = tester.getTopLeft(find.text('Old salary')).dy;
        expect(
          taxi,
          lessThan(salary),
          reason: 'unsent entries are listed above the recorded ones',
        );
      },
    );

    testWidgets(
      'an account\'s own activity shows only its unsent entries, with the effect on that account',
      (tester) async {
        await _start(
          tester,
          preload: (bank, cash) => [
            _saved('1', bank, note: 'Bank thing'),
            _saved('2', cash, note: 'Cash thing'),
          ],
        );

        await openTab(tester, 'Accounts');
        await tester.tap(find.text('Cash').first);
        await tester.pumpAndSettle();

        expect(find.text('Cash thing'), findsOneWidget);
        expect(find.text('Bank thing'), findsNothing);
      },
    );

    testWidgets(
      'an unsent transfer is shown once, with its title and the effect on each account',
      (tester) async {
        final r = await _start(
          tester,
          preload: (bank, cash) => [
            OutboxItem.transfer(
              id: 't',
              userId: 'user-1',
              fromAccountId: bank,
              toAccountId: cash,
              amount: const Money(4000),
              date: DateTime.utc(2026, 11, 30),
              createdAt: DateTime.utc(2026, 12, 1, 9),
            ),
          ],
        );

        await openTab(tester, 'Activity');
        expect(find.text('Transfer to Cash'), findsOneWidget);
        expect(find.text('-RWF 4,000'), findsOneWidget);

        await openTab(tester, 'Accounts');
        await tester.tap(find.text('Cash').first);
        await tester.pumpAndSettle();
        expect(find.text('Transfer to Cash'), findsOneWidget);
        expect(
          find.text('+RWF 4,000'),
          findsOneWidget,
          reason: 'the money arrives in Cash once sent',
        );
        expect(r.f.ledger.entryCount, 0);
      },
    );

    testWidgets('nothing is shown when nothing is waiting', (tester) async {
      await _start(tester);
      expect(find.textContaining('waiting to be sent'), findsNothing);
      await openTab(tester, 'Activity');
      expect(find.text('Not sent yet'), findsNothing);
    });
  });

  group('the waiting list', () {
    testWidgets('lists each entry with what is happening to it', (
      tester,
    ) async {
      await _start(
        tester,
        preload: (bank, cash) => [
          _saved('1', bank, note: 'Taxi', amount: 1500),
          _saved('2', cash, note: 'Airtime', amount: 300),
        ],
      );
      await _openOutbox(tester);

      expect(
        find.text('Waiting to be sent'),
        findsNWidgets(3),
        reason: 'the app bar title, and two entries',
      );
      expect(find.text('Taxi'), findsOneWidget);
      expect(find.text('Airtime'), findsOneWidget);
      expect(find.text('-RWF 1,500'), findsOneWidget);
      expect(find.textContaining('Expense · Bank'), findsOneWidget);
      expect(find.textContaining('Expense · Cash'), findsOneWidget);
    });

    testWidgets('an empty list says so', (tester) async {
      await _start(tester, preload: (bank, _) => [_saved('1', bank)]);
      await _openOutbox(tester);
      await _tapVisible(
        tester,
        find.widgetWithText(FilledButton, 'Send all now'),
      );
      expect(find.text('Nothing is waiting to be sent.'), findsOneWidget);
    });

    testWidgets(
      'sending while the connection is still down keeps the entries and says when it will try again',
      (tester) async {
        final r = await _start(
          tester,
          preload: (bank, cash) => [
            _saved('1', bank),
            _saved('2', cash, note: 'Second'),
          ],
        );
        r.f.ledger.failWrites = true;
        await _openOutbox(tester);

        await _tapVisible(
          tester,
          find.widgetWithText(FilledButton, 'Send all now'),
        );

        expect(
          find.textContaining('Will try again at'),
          findsOneWidget,
          reason: 'the first entry is waiting on its retry',
        );
        expect(r.f.outboxStore.saved, hasLength(2));
        expect(r.f.outboxStore.saved.first.attempts, 1);
        expect(
          r.f.ledger.postCalls,
          hasLength(1),
          reason:
              'the pass stopped at the first failure instead of hammering the network',
        );
      },
    );

    testWidgets(
      'when the connection is back, "Send all now" sends everything once and the balances update',
      (tester) async {
        final r = await _start(
          tester,
          preload: (bank, cash) => [
            _saved('1', bank, amount: 1500),
            _saved('2', bank, amount: 500, note: 'Second'),
          ],
        );
        await _openOutbox(tester);

        await _tapVisible(
          tester,
          find.widgetWithText(FilledButton, 'Send all now'),
        );

        expect(find.text('Nothing is waiting to be sent.'), findsOneWidget);
        expect(
          r.f.ledger.postCalls.map((c) => c.operationId),
          ['1', '2'],
          reason: 'in the order they were saved, with their own ids',
        );
        expect(r.f.ledger.balanceOf(r.bankId), 100000 - 1500 - 500);
        expect(r.f.outboxStore.saved, isEmpty);

        await tester.pageBack();
        await tester.pumpAndSettle();
        await openTab(tester, 'Accounts');
        expect(find.text('RWF 98,000'), findsOneWidget);
        expect(find.textContaining('waiting to be sent'), findsNothing);
      },
    );

    testWidgets('"Retry now" on one entry sends only that entry', (
      tester,
    ) async {
      final r = await _start(
        tester,
        preload: (bank, cash) => [
          _saved('1', bank, note: 'First'),
          _saved('2', cash, note: 'Second'),
        ],
      );
      await _openOutbox(tester);

      await tester.tap(find.text('Retry now').last);
      await tester.pumpAndSettle();

      expect(
        r.f.ledger.postCalls.map((c) => c.operationId),
        ['1', '2'],
        reason: 'a forced pass sends what is queued, in order',
      );
    });

    testWidgets(
      'an entry the server refuses is flagged for attention, never retried by itself, and keeps blocking nothing',
      (tester) async {
        final r = await _start(
          tester,
          preload: (bank, cash) => [
            _saved('bad', bank, note: 'Refused one'),
            _saved('good', cash, note: 'Fine one'),
          ],
        );
        r.f.ledger.nextWriteFailure = const DataFailure(
          DataFailureCode.conflict,
          'That account is archived.',
        );
        await _openOutbox(tester);

        await _tapVisible(
          tester,
          find.widgetWithText(FilledButton, 'Send all now'),
        );

        expect(
          find.text('Needs your attention: That account is archived.'),
          findsOneWidget,
        );
        expect(find.text('1 needs your attention.'), findsOneWidget);
        expect(r.f.outboxStore.saved.single.id, 'bad');
        expect(r.f.outboxStore.saved.single.state, OutboxState.needsReview);
        expect(
          r.f.ledger.postCalls.map((c) => c.operationId),
          ['bad', 'good'],
          reason: 'the second one still went',
        );
        expect(r.f.ledger.entryCount, 1);
      },
    );

    testWidgets('a refused entry can be retried once the cause is fixed', (
      tester,
    ) async {
      final r = await _start(
        tester,
        preload: (bank, _) => [
          _saved(
            '1',
            bank,
            state: OutboxState.needsReview,
            message: 'That account is archived.',
          ),
        ],
      );
      await _openOutbox(tester);
      expect(
        find.text('Needs your attention: That account is archived.'),
        findsOneWidget,
      );

      await tester.tap(find.text('Retry now'));
      await tester.pumpAndSettle();

      expect(find.text('Nothing is waiting to be sent.'), findsOneWidget);
      expect(r.f.ledger.entryCount, 1);
    });

    testWidgets(
      'deleting an entry asks first, and says it will never be recorded',
      (tester) async {
        final r = await _start(
          tester,
          preload: (bank, _) => [_saved('1', bank, note: 'Unsent thing')],
        );
        await _openOutbox(tester);

        await tester.tap(find.text('Delete'));
        await tester.pumpAndSettle();
        expect(find.textContaining('never be recorded'), findsOneWidget);

        await tester.tap(find.text('Keep it'));
        await tester.pumpAndSettle();
        expect(find.text('Unsent thing'), findsOneWidget);
        expect(r.f.outboxStore.saved, hasLength(1));

        await tester.tap(find.text('Delete'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
        await tester.pumpAndSettle();

        expect(find.text('Nothing is waiting to be sent.'), findsOneWidget);
        expect(r.f.outboxStore.saved, isEmpty);
        expect(
          r.f.ledger.postCalls,
          isEmpty,
          reason: 'deleting never sends it',
        );
      },
    );

    testWidgets(
      'while account deletion is pending nothing can be sent, and the screen says why',
      (tester) async {
        final r = await _start(
          tester,
          profile: _onboarded(deletion: FakeProfileRepository.scheduledDate),
          preload: (bank, _) => [_saved('1', bank)],
        );
        await _openOutbox(tester);

        expect(
          find.textContaining('read-only while deletion is pending'),
          findsOneWidget,
        );
        expect(
          tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Send all now'),
              )
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, 'Retry now'))
              .onPressed,
          isNull,
        );
        expect(
          find.text('Delete'),
          findsOneWidget,
          reason: 'deleting is still possible',
        );
        expect(r.f.ledger.postCalls, isEmpty);
      },
    );
  });

  group('after a restart and across users', () {
    testWidgets('entries saved earlier are shown again when the app starts', (
      tester,
    ) async {
      await _start(
        tester,
        preload: (bank, _) => [_saved('1', bank, note: 'From last time')],
      );
      expect(find.text('1 entry is waiting to be sent'), findsOneWidget);
      await openTab(tester, 'Activity');
      expect(find.text('From last time'), findsOneWidget);
    });

    testWidgets(
      'another user\'s saved entries are never shown, and are removed from the phone',
      (tester) async {
        final r = await _start(
          tester,
          preload: (bank, _) => [
            _saved('mine', bank, note: 'Mine'),
            _saved('theirs', bank, user: 'someone-else', note: 'Theirs'),
          ],
        );

        expect(find.text('1 entry is waiting to be sent'), findsOneWidget);
        await openTab(tester, 'Activity');
        expect(find.text('Mine'), findsOneWidget);
        expect(find.text('Theirs'), findsNothing);
        expect(r.f.outboxStore.saved.map((i) => i.id), ['mine']);
      },
    );

    testWidgets(
      'if saved entries could not be read, the person is told and can dismiss the warning',
      (tester) async {
        await _start(tester, recovered: true);

        expect(
          find.text('Some saved entries could not be read'),
          findsOneWidget,
        );
        expect(find.textContaining('may have been lost'), findsOneWidget);

        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        expect(find.text('Some saved entries could not be read'), findsNothing);
      },
    );

    testWidgets(
      'an entry saved right at start-up is not lost behind the load',
      (tester) async {
        final r = await _start(tester);
        r.f.connectivity.online = false;
        await _saveTransaction(tester, note: 'Early');
        expect(r.f.outboxStore.saved.map((i) => i.description), ['Early']);
      },
    );
  });

  group('signing out', () {
    Future<void> openSettings(WidgetTester tester) async {
      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
    }

    testWidgets('with nothing waiting it signs out straight away', (
      tester,
    ) async {
      await _start(tester);
      await openSettings(tester);
      await tester.tap(find.text('Sign out'));
      await tester.pumpAndSettle();
      expect(find.text('Sign in to your account'), findsOneWidget);
    });

    testWidgets(
      'with unsent entries it warns, and "Stay signed in" changes nothing',
      (tester) async {
        final r = await _start(
          tester,
          preload: (bank, _) => [_saved('1', bank), _saved('2', bank)],
        );
        await openSettings(tester);

        await tester.tap(find.text('Sign out'));
        await tester.pumpAndSettle();
        expect(
          find.text('Sign out and delete unsent entries?'),
          findsOneWidget,
        );
        expect(
          find.textContaining('2 entries have not been sent yet'),
          findsOneWidget,
        );

        await tester.tap(find.text('Stay signed in'));
        await tester.pumpAndSettle();

        expect(find.text('Sign in to your account'), findsNothing);
        expect(r.f.outboxStore.saved, hasLength(2));
      },
    );

    testWidgets(
      'confirming deletes the unsent entries from the phone and signs out',
      (tester) async {
        final r = await _start(
          tester,
          preload: (bank, _) => [_saved('1', bank)],
        );
        await openSettings(tester);

        await tester.tap(find.text('Sign out'));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('1 entry has not been sent yet'),
          findsOneWidget,
        );
        await tester.tap(find.text('Delete and sign out'));
        await tester.pumpAndSettle();

        expect(find.text('Sign in to your account'), findsOneWidget);
        expect(
          r.f.outboxStore.saved,
          isEmpty,
          reason: 'nothing is left on the phone for the next person',
        );
        expect(
          r.f.ledger.postCalls,
          isEmpty,
          reason: 'and nothing was sent behind the person\'s back',
        );
      },
    );
  });

  group('the controller', () {
    testWidgets(
      'sending while another pass is already running does nothing extra',
      (tester) async {
        final r = await _start(
          tester,
          preload: (bank, _) => [_saved('1', bank)],
        );
        final c = _controller(tester);

        await Future.wait([c.syncDue(force: true), c.syncDue(force: true)]);
        await tester.pumpAndSettle();

        expect(r.f.ledger.postCalls, hasLength(1));
        expect(r.f.ledger.entryCount, 1);
      },
    );

    testWidgets(
      'an entry the server already has (its reply was lost) is sent again and still recorded once',
      (tester) async {
        final r = await _start(tester);
        final c = _controller(tester);
        const id = 'lost-reply-id';

        // The first attempt reached the server, but the phone never heard back.
        await r.f.transactions.post(
          operationId: id,
          accountId: r.bankId,
          amount: const Money(900),
          type: TransactionType.expense,
          date: DateTime.utc(2026, 11, 30),
          description: 'Sent once already',
        );
        await c.enqueuePost(
          operationId: id,
          accountId: r.bankId,
          amount: const Money(900),
          type: TransactionType.expense,
          date: DateTime.utc(2026, 11, 30),
          description: 'Sent once already',
        );
        expect(r.f.ledger.entryCount, 1);

        await c.syncDue(force: true);
        await tester.pumpAndSettle();

        expect(r.f.ledger.postCalls.map((x) => x.operationId), [id, id]);
        expect(
          r.f.ledger.entryCount,
          1,
          reason: 'the repeat was recognised, not posted again',
        );
        expect(
          r.f.ledger.balanceOf(r.bankId),
          100000 - 900,
          reason: 'charged once',
        );
        expect(r.f.outboxStore.saved, isEmpty);
      },
    );
  });
}
