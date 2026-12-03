import 'package:finpilot/core/errors/data_failure.dart';
import 'package:finpilot/features/accounts/domain/account.dart';
import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/dashboard/presentation/home_screen.dart';
import 'package:finpilot/features/profile/domain/profile_repository.dart';
import 'package:finpilot/features/outbox/presentation/outbox_providers.dart';
import 'package:finpilot/features/transactions/domain/ledger.dart';
import 'package:finpilot/features/transactions/presentation/transactions_providers.dart';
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

Future<LedgerFixture> _start(
  WidgetTester tester, {
  void Function(LedgerFixture f)? seed,
  FakeProfileRepository? profile,
}) async {
  final fixture = LedgerFixture();
  seed?.call(fixture);
  await pumpApp(
    tester,
    auth: FakeAuthRepository(initialUser: _user),
    profile: profile ?? _onboarded(),
    ledger: fixture,
  );
  return fixture;
}

Future<void> _scrollToLoadMore(WidgetTester tester) async {
  final button = find.text('Load older transactions');
  await tester.scrollUntilVisible(
    button,
    400,
    scrollable: find.byType(Scrollable).last,
  );
  // Fully reveal it: "visible" can mean only partly, with the bottom bar covering the tap point.
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
}

void main() {
  group('accounts', () {
    testWidgets(
      'with no accounts the overview and accounts tab invite the first one',
      (tester) async {
        await _start(tester);
        expect(find.text('No accounts yet'), findsOneWidget);
        expect(
          find.widgetWithText(FilledButton, 'Add an account'),
          findsOneWidget,
        );

        await openTab(tester, 'Accounts');
        expect(find.text('Add your first account'), findsOneWidget);
      },
    );

    testWidgets('adding an account saves it and shows it with its balance', (
      tester,
    ) async {
      final f = await _start(tester);
      await openTab(tester, 'Accounts');

      await tester.tap(
        find.widgetWithText(FloatingActionButton, 'Add account'),
      );
      await tester.pumpAndSettle();

      await tester.enterText(field('Account name'), '  MoMo  ');
      await tester.tap(find.text('Bank'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mobile money').last);
      await tester.pumpAndSettle();
      await tester.enterText(field('Provider (optional)'), 'MTN');
      await tester.enterText(field('Current balance (RWF)'), '25,000');
      await tester.tap(find.widgetWithText(FilledButton, 'Save account'));
      await tester.pumpAndSettle();

      final call = f.accounts.createCalls.single;
      expect(call.name, '  MoMo  '); // trimming is the repository's job
      expect(call.type, AccountType.mobileMoney);
      expect(call.opening, 25000);
      expect(call.provider, 'MTN');

      expect(find.text('MoMo'), findsOneWidget);
      expect(find.text('RWF 25,000'), findsOneWidget);
      expect(find.text('Mobile money · MTN'), findsOneWidget);
    });

    testWidgets('a blank balance means zero, and a name is required', (
      tester,
    ) async {
      final f = await _start(tester);
      await openTab(tester, 'Accounts');
      await tester.tap(
        find.widgetWithText(FloatingActionButton, 'Add account'),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(FilledButton, 'Save account'));
      await tester.pumpAndSettle();
      expect(find.text('Enter a name for the account.'), findsOneWidget);
      expect(f.accounts.createCalls, isEmpty);

      await tester.enterText(field('Account name'), 'Cash box');
      await tester.tap(find.widgetWithText(FilledButton, 'Save account'));
      await tester.pumpAndSettle();
      expect(f.accounts.createCalls.single.opening, 0);
    });

    testWidgets('decimals and text are rejected as an opening balance', (
      tester,
    ) async {
      final f = await _start(tester);
      await openTab(tester, 'Accounts');
      await tester.tap(
        find.widgetWithText(FloatingActionButton, 'Add account'),
      );
      await tester.pumpAndSettle();

      await tester.enterText(field('Account name'), 'Savings');
      await tester.enterText(field('Current balance (RWF)'), '12.5');
      await tester.tap(find.widgetWithText(FilledButton, 'Save account'));
      await tester.pumpAndSettle();

      expect(
        find.text('Enter a whole amount in RWF, for example 5,000.'),
        findsOneWidget,
      );
      expect(f.accounts.createCalls, isEmpty);
    });

    testWidgets('a save failure is shown and the form is kept', (tester) async {
      final f = await _start(tester);
      f.ledger.nextWriteFailure = const DataFailure(
        DataFailureCode.network,
        'Cannot reach FinPilot. Check your connection and try again.',
      );
      await openTab(tester, 'Accounts');
      await tester.tap(
        find.widgetWithText(FloatingActionButton, 'Add account'),
      );
      await tester.pumpAndSettle();

      await tester.enterText(field('Account name'), 'Savings');
      await tester.tap(find.widgetWithText(FilledButton, 'Save account'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Cannot reach FinPilot'), findsOneWidget);
      expect(find.text('Savings'), findsOneWidget);
    });

    testWidgets(
      'balances come from the ledger and overdrawn accounts are flagged in text',
      (tester) async {
        await _start(
          tester,
          seed: (f) {
            final bank = f.ledger.addAccount('Bank', opening: 100000);
            final cash = f.ledger.addAccount('Cash', type: AccountType.cash);
            f.ledger.seedEntry(
              bank,
              TransactionType.income,
              50000,
              DateTime(2026, 11, 1),
            );
            f.ledger.seedEntry(
              cash,
              TransactionType.expense,
              500,
              DateTime(2026, 11, 2),
            );
          },
        );

        await openTab(tester, 'Accounts');
        expect(find.text('RWF 150,000'), findsOneWidget);
        expect(find.text('-RWF 500'), findsOneWidget);
        expect(find.text('Overdrawn'), findsOneWidget);
      },
    );

    testWidgets('the overview totals the balances and warns about overdrafts', (
      tester,
    ) async {
      await _start(
        tester,
        seed: (f) {
          f.ledger.addAccount('Bank', opening: 10000);
          final cash = f.ledger.addAccount('Cash', type: AccountType.cash);
          f.ledger.seedEntry(
            cash,
            TransactionType.expense,
            2500,
            DateTime(2026, 11, 2),
          );
        },
      );

      expect(find.text('Total across 2 accounts'), findsOneWidget);
      expect(find.text('RWF 7,500'), findsOneWidget);
      expect(find.text('Cash is overdrawn.'), findsOneWidget);
    });

    testWidgets('accounts that fail to load offer a retry', (tester) async {
      final f = await _start(tester, seed: (f) => f.ledger.addAccount('Bank'));
      f.ledger.failReads = true;
      await openTab(tester, 'Accounts');
      // The list was already loaded, so force a refresh by pulling down.
      await tester.drag(find.text('Bank').first, const Offset(0, 400));
      await tester.pumpAndSettle();
      expect(find.text('Accounts could not be loaded.'), findsOneWidget);

      f.ledger.failReads = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('Accounts could not be loaded.'), findsNothing);
      expect(find.text('Bank'), findsWidgets);
    });

    testWidgets(
      'account detail shows only that account and pre-selects it for new entries',
      (tester) async {
        await _start(
          tester,
          seed: (f) {
            final bank = f.ledger.addAccount('Bank', opening: 1000);
            final cash = f.ledger.addAccount('Cash', type: AccountType.cash);
            f.ledger.seedEntry(
              bank,
              TransactionType.income,
              500,
              DateTime(2026, 11, 1),
              description: 'Bank salary',
            );
            f.ledger.seedEntry(
              cash,
              TransactionType.expense,
              100,
              DateTime(2026, 11, 2),
              description: 'Cash lunch',
            );
          },
        );

        await openTab(tester, 'Accounts');
        await tester.tap(
          find.text('Cash').first,
        ); // the title; the subtitle repeats the type label
        await tester.pumpAndSettle();

        expect(find.text('Cash lunch'), findsOneWidget);
        expect(find.text('Bank salary'), findsNothing);
        expect(find.text('Opening balance RWF 0'), findsOneWidget);

        await tester.tap(find.widgetWithText(FilledButton, 'Add'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(DropdownButtonFormField<String>).first,
            matching: find.text('Cash'),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'archiving asks first, then removes the account from the lists',
      (tester) async {
        await _start(tester, seed: (f) => f.ledger.addAccount('Old account'));
        await openTab(tester, 'Accounts');
        await tester.tap(find.text('Old account'));
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Account options'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Archive account'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Its history is kept'), findsOneWidget);
        await tester.tap(find.widgetWithText(FilledButton, 'Archive'));
        await tester.pumpAndSettle();

        expect(find.text('Old account'), findsNothing);
        expect(find.text('Add your first account'), findsOneWidget);
      },
    );

    testWidgets(
      'archiving an account with a balance says it leaves the total',
      (tester) async {
        await _start(
          tester,
          seed: (f) => f.ledger.addAccount('Savings', opening: 25000),
        );
        await openTab(tester, 'Accounts');
        await tester.tap(find.text('Savings'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Account options'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Archive account'));
        await tester.pumpAndSettle();
        expect(
          find.textContaining(
            'balance of RWF 25,000 will no longer be counted',
          ),
          findsOneWidget,
        );
      },
    );
  });

  group('recording transactions', () {
    Future<LedgerFixture> startWithBank(WidgetTester tester) => _start(
      tester,
      seed: (f) => f.ledger.addAccount('Bank', opening: 100000),
    );

    Future<void> openAddTransaction(WidgetTester tester) async {
      await openTab(tester, 'Activity');
      await tester.tap(
        find.widgetWithText(FloatingActionButton, 'Add transaction'),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('saving an expense updates the activity list and the balance', (
      tester,
    ) async {
      final f = await startWithBank(tester);
      await openAddTransaction(tester);

      await tester.enterText(field('Amount (RWF)'), '5,000');
      await tester.enterText(field('Note (optional)'), 'Lunch');
      await tester.tap(find.widgetWithText(FilledButton, 'Save transaction'));
      await tester.pumpAndSettle();

      expect(f.ledger.postCalls.single.amount, 5000);
      expect(f.ledger.postCalls.single.type, TransactionType.expense);
      expect(find.text('Lunch'), findsOneWidget);
      expect(find.text('-RWF 5,000'), findsOneWidget);

      await openTab(tester, 'Accounts');
      expect(find.text('RWF 95,000'), findsOneWidget);
    });

    testWidgets('income is recorded as a positive entry', (tester) async {
      final f = await startWithBank(tester);
      await openAddTransaction(tester);

      await tester.tap(find.text('Expense'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Income').last);
      await tester.pumpAndSettle();
      await tester.enterText(field('Amount (RWF)'), '20000');
      await tester.tap(find.widgetWithText(FilledButton, 'Save transaction'));
      await tester.pumpAndSettle();

      expect(f.ledger.postCalls.single.type, TransactionType.income);
      expect(find.text('+RWF 20,000'), findsOneWidget);
    });

    testWidgets('a category is offered per kind and sent with the entry', (
      tester,
    ) async {
      final f = await startWithBank(tester);
      await openAddTransaction(tester);

      await tester.tap(find.text('No category'));
      await tester.pumpAndSettle();
      expect(find.text('Food'), findsWidgets);
      expect(
        find.text('Salary'),
        findsNothing,
      ); // income category is not offered for an expense
      await tester.tap(find.text('Food').last);
      await tester.pumpAndSettle();

      await tester.enterText(field('Amount (RWF)'), '700');
      await tester.tap(find.widgetWithText(FilledButton, 'Save transaction'));
      await tester.pumpAndSettle();

      expect(f.ledger.postCalls.single.categoryId, 'cat-food');
    });

    testWidgets(
      'zero, decimal and non-numeric amounts are rejected before anything is sent',
      (tester) async {
        final f = await startWithBank(tester);
        await openAddTransaction(tester);

        for (final bad in ['0', '12.5', 'abc', '']) {
          await tester.enterText(field('Amount (RWF)'), bad);
          await tester.tap(
            find.widgetWithText(FilledButton, 'Save transaction'),
          );
          await tester.pumpAndSettle();
          expect(
            find.textContaining(
              RegExp('Enter a whole amount|greater than zero'),
            ),
            findsOneWidget,
            reason: 'input "$bad"',
          );
        }
        expect(f.ledger.postCalls, isEmpty);
      },
    );

    testWidgets('a note over 500 characters is rejected', (tester) async {
      final f = await startWithBank(tester);
      await openAddTransaction(tester);

      await tester.enterText(field('Amount (RWF)'), '100');
      await tester.enterText(field('Note (optional)'), 'x' * 501);
      await tester.tap(find.widgetWithText(FilledButton, 'Save transaction'));
      await tester.pumpAndSettle();

      expect(find.text('Use 500 characters or fewer.'), findsOneWidget);
      expect(f.ledger.postCalls, isEmpty);
    });

    testWidgets(
      'a dropped connection saves the entry on the phone under the same operation id, and sending it later posts once',
      (tester) async {
        final f = await startWithBank(tester);
        f.ledger.failWrites = true;
        await openAddTransaction(tester);

        await tester.enterText(field('Amount (RWF)'), '3,000');
        await tester.tap(find.widgetWithText(FilledButton, 'Save transaction'));
        await tester.pumpAndSettle();

        expect(find.text(kSavedOfflineMessage), findsOneWidget);
        expect(
          find.text('Save transaction'),
          findsNothing,
          reason: 'the form closed',
        );
        expect(f.ledger.entryCount, 0);
        expect(f.outboxStore.saved, hasLength(1));
        expect(
          f.outboxStore.saved.single.id,
          f.ledger.postCalls.single.operationId,
          reason:
              'queued under the id of the attempt that may have reached the server',
        );

        // The connection returns and the queue is sent.
        f.ledger.failWrites = false;
        final container = ProviderScope.containerOf(
          tester.element(find.byType(HomeScreen)),
        );
        await container
            .read(outboxControllerProvider.notifier)
            .syncDue(force: true);
        await tester.pumpAndSettle();

        expect(f.ledger.postCalls, hasLength(2));
        expect(
          f.ledger.postCalls[1].operationId,
          f.ledger.postCalls[0].operationId,
        );
        expect(f.ledger.entryCount, 1);
        expect(f.outboxStore.saved, isEmpty);
      },
    );

    testWidgets('different entries get different operation ids', (
      tester,
    ) async {
      final f = await startWithBank(tester);
      for (var i = 0; i < 2; i++) {
        await openAddTransaction(tester);
        await tester.enterText(field('Amount (RWF)'), '${100 + i}');
        await tester.tap(find.widgetWithText(FilledButton, 'Save transaction'));
        await tester.pumpAndSettle();
      }
      expect(
        f.ledger.postCalls[0].operationId,
        isNot(f.ledger.postCalls[1].operationId),
      );
    });

    testWidgets(
      'if the server says the id was already used, the form warns and switches to a new id',
      (tester) async {
        final f = await startWithBank(tester);
        await openAddTransaction(tester);

        await tester.enterText(field('Amount (RWF)'), '1,000');
        await tester.tap(find.widgetWithText(FilledButton, 'Save transaction'));
        await tester.pumpAndSettle(); // first save succeeds and closes the form

        await openAddTransaction(tester);
        f.ledger.nextWriteFailure = const DataFailure(
          DataFailureCode.idempotencyReused,
          'This entry may already have been saved. Check Activity before trying again.',
        );
        await tester.enterText(field('Amount (RWF)'), '2,000');
        await tester.tap(find.widgetWithText(FilledButton, 'Save transaction'));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('may already have been saved'),
          findsOneWidget,
        );

        await tester.tap(find.widgetWithText(FilledButton, 'Save transaction'));
        await tester.pumpAndSettle();
        final ids = f.ledger.postCalls.map((c) => c.operationId).toList();
        expect(ids[2], isNot(ids[1]));
      },
    );

    testWidgets(
      'without accounts, adding a transaction explains what to do first',
      (tester) async {
        await _start(tester);
        await openTab(tester, 'Activity');
        await tester.tap(
          find.widgetWithText(FloatingActionButton, 'Add transaction'),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('Add an account first'), findsOneWidget);
      },
    );
  });

  group('transfers', () {
    Future<LedgerFixture> startWithTwo(WidgetTester tester) => _start(
      tester,
      seed: (f) {
        f.ledger.addAccount('Bank', opening: 10000);
        f.ledger.addAccount('Cash', type: AccountType.cash, opening: 0);
      },
    );

    testWidgets(
      'a transfer moves money between accounts and shows on both sides',
      (tester) async {
        final f = await startWithTwo(tester);

        await tester.tap(find.widgetWithText(OutlinedButton, 'Transfer'));
        await tester.pumpAndSettle();
        await tester.enterText(field('Amount (RWF)'), '2,000');
        await tester.tap(find.widgetWithText(FilledButton, 'Transfer'));
        await tester.pumpAndSettle();

        expect(f.transactions.transferCalls.single.amount, 2000);
        await openTab(tester, 'Accounts');
        expect(find.text('RWF 8,000'), findsOneWidget);
        expect(find.text('RWF 2,000'), findsOneWidget);

        await openTab(tester, 'Activity');
        expect(find.text('Transfer to Cash'), findsOneWidget);
        expect(find.text('Transfer from Bank'), findsOneWidget);
      },
    );

    testWidgets('choosing the same account for both sides is refused', (
      tester,
    ) async {
      final f = await startWithTwo(tester);
      await tester.tap(find.widgetWithText(OutlinedButton, 'Transfer'));
      await tester.pumpAndSettle();

      // "To" defaults to Cash; make "From" Cash too.
      await tester.tap(find.text('Bank').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cash').last);
      await tester.pumpAndSettle();
      await tester.enterText(field('Amount (RWF)'), '100');
      await tester.tap(find.widgetWithText(FilledButton, 'Transfer'));
      await tester.pumpAndSettle();

      expect(find.text('Choose a different account.'), findsOneWidget);
      expect(f.transactions.transferCalls, isEmpty);
    });

    testWidgets(
      'transferring more than the balance warns but is allowed, and flags the account',
      (tester) async {
        final f = await startWithTwo(tester);
        await tester.tap(find.widgetWithText(OutlinedButton, 'Transfer'));
        await tester.pumpAndSettle();

        await tester.enterText(field('Amount (RWF)'), '12,000');
        await tester.pump();
        expect(
          find.text('Bank will be overdrawn by RWF 2,000.'),
          findsOneWidget,
        );

        await tester.tap(find.widgetWithText(FilledButton, 'Transfer'));
        await tester.pumpAndSettle();
        expect(f.transactions.transferCalls, hasLength(1));

        await openTab(tester, 'Accounts');
        expect(find.text('-RWF 2,000'), findsOneWidget);
        expect(find.text('Overdrawn'), findsOneWidget);
      },
    );

    testWidgets(
      'a transfer made offline is saved under its operation id and sent once later',
      (tester) async {
        final f = await startWithTwo(tester);
        f.ledger.failWrites = true;
        await tester.tap(find.widgetWithText(OutlinedButton, 'Transfer'));
        await tester.pumpAndSettle();

        await tester.enterText(field('Amount (RWF)'), '500');
        await tester.tap(find.widgetWithText(FilledButton, 'Transfer'));
        await tester.pumpAndSettle();

        expect(find.text(kSavedOfflineMessage), findsOneWidget);
        expect(
          f.outboxStore.saved.single.id,
          f.transactions.transferCalls.single.operationId,
        );

        f.ledger.failWrites = false;
        final container = ProviderScope.containerOf(
          tester.element(find.byType(HomeScreen)),
        );
        await container
            .read(outboxControllerProvider.notifier)
            .syncDue(force: true);
        await tester.pumpAndSettle();

        final calls = f.transactions.transferCalls;
        expect(calls, hasLength(2));
        expect(calls[1].operationId, calls[0].operationId);
        expect(f.ledger.entryCount, 2); // exactly one out leg and one in leg
      },
    );

    testWidgets('with one account, transfer is unavailable and explained', (
      tester,
    ) async {
      await _start(tester, seed: (f) => f.ledger.addAccount('Bank'));
      expect(
        tester
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, 'Transfer'),
            )
            .onPressed,
        isNull,
      );
    });
  });

  group('reversing', () {
    Future<LedgerFixture> startWithExpense(WidgetTester tester) => _start(
      tester,
      seed: (f) {
        final bank = f.ledger.addAccount('Bank', opening: 10000);
        f.ledger.seedEntry(
          bank,
          TransactionType.expense,
          4000,
          DateTime(2026, 11, 5),
          description: 'Phone case',
        );
      },
    );

    testWidgets(
      'reversing restores the balance, keeps the original, and flags it as reversed',
      (tester) async {
        final f = await startWithExpense(tester);
        await openTab(tester, 'Activity');

        await tester.tap(find.text('Phone case'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Reverse this entry'));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('The original stays in your history'),
          findsOneWidget,
        );

        await tester.enterText(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextFormField),
          ),
          'Wrong amount',
        );
        await tester.tap(find.widgetWithText(FilledButton, 'Reverse'));
        await tester.pumpAndSettle();

        expect(f.transactions.reverseCalls.single.reason, 'Wrong amount');
        expect(find.text('Entry reversed.'), findsOneWidget);
        expect(find.text('Reversed'), findsOneWidget);
        expect(
          find.text('Phone case'),
          findsOneWidget,
        ); // history is not erased
        expect(f.ledger.balanceOf(f.ledger.accounts().first.id), 10000);
      },
    );

    testWidgets('a reason is required', (tester) async {
      final f = await startWithExpense(tester);
      await openTab(tester, 'Activity');
      await tester.tap(find.text('Phone case'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reverse this entry'));
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(FilledButton, 'Reverse'));
      await tester.pumpAndSettle();

      expect(
        find.text('Enter a reason of at least 3 characters.'),
        findsOneWidget,
      );
      expect(f.transactions.reverseCalls, isEmpty);
    });

    testWidgets('cancelling the dialog reverses nothing', (tester) async {
      final f = await startWithExpense(tester);
      await openTab(tester, 'Activity');
      await tester.tap(find.text('Phone case'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reverse this entry'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(f.transactions.reverseCalls, isEmpty);
    });

    testWidgets(
      'an already reversed entry and a reversal itself cannot be reversed again',
      (tester) async {
        await startWithExpense(tester);
        await openTab(tester, 'Activity');

        await tester.tap(find.text('Phone case'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Reverse this entry'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextFormField),
          ),
          'Mistake',
        );
        await tester.tap(find.widgetWithText(FilledButton, 'Reverse'));
        await tester.pumpAndSettle();

        // The original is now marked reversed: no reverse button, and it says why.
        await tester.tap(find.text('Phone case'));
        await tester.pumpAndSettle();
        expect(find.text('Reverse this entry'), findsNothing);
        expect(find.text('This entry has been reversed.'), findsOneWidget);
        await tester.tapAt(const Offset(10, 10)); // dismiss the sheet
        await tester.pumpAndSettle();

        await tester.tap(find.textContaining('Reversal: Mistake'));
        await tester.pumpAndSettle();
        expect(find.text('Reverse this entry'), findsNothing);
        expect(find.text('This entry cancels an earlier one.'), findsOneWidget);
      },
    );

    testWidgets(
      'a transfer is reversed as a whole: both sides, both balances, originals kept',
      (tester) async {
        final f = await _start(
          tester,
          seed: (f) {
            f.ledger.addAccount('Bank', opening: 5000);
            f.ledger.addAccount('Cash');
          },
        );
        await tester.tap(find.widgetWithText(OutlinedButton, 'Transfer'));
        await tester.pumpAndSettle();
        await tester.enterText(field('Amount (RWF)'), '1,000');
        await tester.tap(find.widgetWithText(FilledButton, 'Transfer'));
        await tester.pumpAndSettle();

        await openTab(tester, 'Activity');
        await tester.tap(find.text('Transfer to Cash'));
        await tester.pumpAndSettle();
        expect(
          find.text('Reverse this entry'),
          findsNothing,
          reason: 'a single leg is never offered',
        );
        await tester.tap(find.text('Reverse this transfer'));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('Both sides are reversed together'),
          findsOneWidget,
        );
        await tester.enterText(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextFormField),
          ),
          'Wrong account',
        );
        await tester.tap(find.widgetWithText(FilledButton, 'Reverse'));
        await tester.pumpAndSettle();

        expect(
          f.transactions.reverseTransferCalls.single.reason,
          'Wrong account',
        );
        expect(
          f.transactions.reverseCalls,
          isEmpty,
          reason: 'not done leg by leg',
        );
        expect(find.text('Transfer reversed.'), findsOneWidget);
        expect(
          find.text('Reversed'),
          findsNWidgets(2),
          reason: 'both original legs are marked',
        );
        expect(f.ledger.balanceOf(f.ledger.accounts()[0].id), 5000);
        expect(f.ledger.balanceOf(f.ledger.accounts()[1].id), 0);
      },
    );

    testWidgets('a reversed transfer is no longer offered for reversal', (
      tester,
    ) async {
      await _start(
        tester,
        seed: (f) {
          f.ledger.addAccount('Bank', opening: 5000);
          f.ledger.addAccount('Cash');
        },
      );
      await tester.tap(find.widgetWithText(OutlinedButton, 'Transfer'));
      await tester.pumpAndSettle();
      await tester.enterText(field('Amount (RWF)'), '1,000');
      await tester.tap(find.widgetWithText(FilledButton, 'Transfer'));
      await tester.pumpAndSettle();
      await openTab(tester, 'Activity');
      await tester.tap(find.text('Transfer to Cash'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reverse this transfer'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextFormField),
        ),
        'Mistake',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Reverse'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Transfer to Cash'));
      await tester.pumpAndSettle();
      expect(find.text('Reverse this transfer'), findsNothing);
      expect(find.text('This entry has been reversed.'), findsOneWidget);
    });

    testWidgets('a failed transfer reversal is reported and nothing changes', (
      tester,
    ) async {
      final f = await _start(
        tester,
        seed: (f) {
          f.ledger.addAccount('Bank', opening: 5000);
          f.ledger.addAccount('Cash');
        },
      );
      await tester.tap(find.widgetWithText(OutlinedButton, 'Transfer'));
      await tester.pumpAndSettle();
      await tester.enterText(field('Amount (RWF)'), '1,000');
      await tester.tap(find.widgetWithText(FilledButton, 'Transfer'));
      await tester.pumpAndSettle();

      f.ledger.nextWriteFailure = const DataFailure(
        DataFailureCode.conflict,
        'This transfer has already been reversed.',
      );
      await openTab(tester, 'Activity');
      await tester.tap(find.text('Transfer to Cash'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reverse this transfer'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextFormField),
        ),
        'Because',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Reverse'));
      await tester.pumpAndSettle();

      expect(
        find.text('This transfer has already been reversed.'),
        findsOneWidget,
      );
      expect(find.text('Reversed'), findsNothing);
    });

    testWidgets('a failed reversal is reported and the entry is unchanged', (
      tester,
    ) async {
      final f = await startWithExpense(tester);
      f.ledger.nextWriteFailure = const DataFailure(
        DataFailureCode.conflict,
        'This entry has already been reversed.',
      );
      await openTab(tester, 'Activity');
      await tester.tap(find.text('Phone case'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reverse this entry'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextFormField),
        ),
        'Because',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Reverse'));
      await tester.pumpAndSettle();

      expect(
        find.text('This entry has already been reversed.'),
        findsOneWidget,
      );
      expect(find.text('Reversed'), findsNothing);
    });
  });

  group('activity paging', () {
    testWidgets('loads 30 at a time, in date order, with no repeats or gaps', (
      tester,
    ) async {
      await _start(
        tester,
        seed: (f) {
          final id = f.ledger.addAccount('Bank');
          for (var i = 0; i < 70; i++) {
            f.ledger.seedEntry(
              id,
              TransactionType.income,
              10 + i,
              DateTime(2026, 1, 1).add(Duration(hours: i)),
              description: 'entry $i',
            );
          }
        },
      );
      await openTab(tester, 'Activity');

      final container = ProviderScope.containerOf(
        tester.element(find.byType(HomeScreen)),
      );
      ActivityState state() =>
          container.read(activityProvider(null)).requireValue;

      expect(state().entries, hasLength(30));
      expect(state().entries.first.description, 'entry 69'); // newest first
      expect(state().hasMore, isTrue);

      await _scrollToLoadMore(tester);
      await tester.tap(find.text('Load older transactions'));
      await tester.pumpAndSettle();
      expect(state().entries, hasLength(60));

      await _scrollToLoadMore(tester);
      await tester.tap(find.text('Load older transactions'));
      await tester.pumpAndSettle();

      final entries = state().entries;
      expect(entries, hasLength(70));
      expect(state().hasMore, isFalse);
      expect(
        entries.map((e) => e.id).toSet(),
        hasLength(70),
        reason: 'no repeats',
      );
      expect(entries.map((e) => e.description), [
        for (var i = 69; i >= 0; i--) 'entry $i',
      ], reason: 'no gaps, strict order');
      expect(find.text('Load older transactions'), findsNothing);
    });

    testWidgets(
      'entries with identical timestamps are neither skipped nor repeated across pages',
      (tester) async {
        await _start(
          tester,
          seed: (f) {
            final id = f.ledger.addAccount('Bank');
            final same = DateTime(2026, 5, 5, 9);
            for (var i = 0; i < 45; i++) {
              f.ledger.seedEntry(
                id,
                TransactionType.income,
                1 + i,
                same,
                description: 'same $i',
              );
            }
          },
        );
        await openTab(tester, 'Activity');
        final container = ProviderScope.containerOf(
          tester.element(find.byType(HomeScreen)),
        );

        await _scrollToLoadMore(tester);
        await tester.tap(find.text('Load older transactions'));
        await tester.pumpAndSettle();

        final entries = container
            .read(activityProvider(null))
            .requireValue
            .entries;
        expect(entries, hasLength(45));
        expect(entries.map((e) => e.id).toSet(), hasLength(45));
      },
    );

    testWidgets(
      'a failed "load more" keeps what is shown, explains, and can be retried',
      (tester) async {
        final f = await _start(
          tester,
          seed: (f) {
            final id = f.ledger.addAccount('Bank');
            for (var i = 0; i < 40; i++) {
              f.ledger.seedEntry(
                id,
                TransactionType.income,
                1 + i,
                DateTime(2026, 1, 1).add(Duration(hours: i)),
                description: 'entry $i',
              );
            }
          },
        );
        await openTab(tester, 'Activity');
        await _scrollToLoadMore(tester);

        f.ledger.failReads = true;
        await tester.tap(find.text('Load older transactions'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Cannot reach FinPilot'), findsOneWidget);
        final container = ProviderScope.containerOf(
          tester.element(find.byType(HomeScreen)),
        );
        expect(
          container.read(activityProvider(null)).requireValue.entries,
          hasLength(30),
          reason: 'what was shown is kept',
        );

        f.ledger.failReads = false;
        await _scrollToLoadMore(tester);
        await tester.tap(find.text('Load older transactions'));
        await tester.pumpAndSettle();
        expect(
          container.read(activityProvider(null)).requireValue.entries,
          hasLength(40),
        );
        expect(find.textContaining('Cannot reach FinPilot'), findsNothing);
      },
    );

    testWidgets('activity that cannot be loaded offers a retry', (
      tester,
    ) async {
      final fixture = LedgerFixture()..ledger.addAccount('Bank');
      fixture.ledger.failReads = true;
      await pumpApp(
        tester,
        auth: FakeAuthRepository(initialUser: _user),
        profile: _onboarded(),
        ledger: fixture,
      );
      await openTab(tester, 'Activity');
      expect(find.text('Activity could not be loaded.'), findsOneWidget);

      fixture.ledger.failReads = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('Activity could not be loaded.'), findsNothing);
    });

    testWidgets('an empty ledger says so', (tester) async {
      await _start(tester, seed: (f) => f.ledger.addAccount('Bank'));
      await openTab(tester, 'Activity');
      expect(find.textContaining('Nothing recorded yet'), findsOneWidget);
    });
  });

  group('while account deletion is pending (read-only)', () {
    FakeProfileRepository pending() =>
        _onboarded(deletion: FakeProfileRepository.scheduledDate);

    testWidgets('every add button is disabled', (tester) async {
      await _start(
        tester,
        profile: pending(),
        seed: (f) {
          f.ledger.addAccount('Bank');
          f.ledger.addAccount('Cash');
        },
      );

      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Transaction'),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, 'Transfer'),
            )
            .onPressed,
        isNull,
      );

      for (final tab in ['Accounts', 'Activity']) {
        await openTab(tester, tab);
        await tester.tap(find.byType(FloatingActionButton));
        await tester.pump();
        expect(find.textContaining('read-only while deletion'), findsOneWidget);
        expect(
          find.text('Add account'),
          tab == 'Accounts' ? findsOneWidget : findsNothing,
        );
        ScaffoldMessenger.of(
          tester.element(find.byType(Scaffold).first),
        ).clearSnackBars();
        await tester.pumpAndSettle();
      }
    });

    testWidgets(
      'history stays readable and reversal is disabled with an explanation',
      (tester) async {
        await _start(
          tester,
          profile: pending(),
          seed: (f) {
            final id = f.ledger.addAccount('Bank', opening: 100);
            f.ledger.seedEntry(
              id,
              TransactionType.expense,
              10,
              DateTime(2026, 11, 5),
              description: 'Snack',
            );
          },
        );
        await openTab(tester, 'Activity');
        expect(find.text('Snack'), findsOneWidget);

        await tester.tap(find.text('Snack'));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<OutlinedButton>(
                find.widgetWithText(OutlinedButton, 'Reverse this entry'),
              )
              .onPressed,
          isNull,
        );
        expect(
          find.textContaining('read-only while deletion is pending'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'writing options in the account menu are disabled, reading ones are not',
      (tester) async {
        await _start(
          tester,
          profile: pending(),
          seed: (f) => f.ledger.addAccount('Bank'),
        );
        await openTab(tester, 'Accounts');
        await tester.tap(find.text('Bank').first);
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Account options'));
        await tester.pumpAndSettle();

        PopupMenuItem<String> item(String label) =>
            tester.widget<PopupMenuItem<String>>(
              find.widgetWithText(PopupMenuItem<String>, label),
            );
        expect(item('Check balance').enabled, isFalse);
        expect(item('Archive account').enabled, isFalse);
        expect(item('Balance checks').enabled, isTrue);
      },
    );
  });
}
