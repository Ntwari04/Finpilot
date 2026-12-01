import 'package:finpilot/core/errors/data_failure.dart';
import 'package:finpilot/features/accounts/domain/account.dart';
import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/profile/domain/profile_repository.dart';
import 'package:finpilot/features/reconciliation/domain/reconciliation.dart';
import 'package:finpilot/features/transactions/domain/ledger.dart';
import 'package:flutter/material.dart';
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

/// A signed-in user with a Bank account holding RWF 100,000.
Future<({LedgerFixture f, String bankId})> _start(
  WidgetTester tester, {
  FakeProfileRepository? profile,
  void Function(LedgerFixture f, String bankId)? seed,
}) async {
  final f = LedgerFixture();
  final bankId = f.ledger.addAccount('Bank', opening: 100000);
  seed?.call(f, bankId);
  await pumpApp(
    tester,
    auth: FakeAuthRepository(initialUser: _user),
    profile: profile ?? _onboarded(),
    ledger: f,
  );
  return (f: f, bankId: bankId);
}

Future<void> _openAccount(WidgetTester tester, String name) async {
  await openTab(tester, 'Accounts');
  await tester.tap(
    find.text(name).first,
  ); // the title; the subtitle repeats the type label
  await tester.pumpAndSettle();
}

Future<void> _openMenu(WidgetTester tester, String item) async {
  await tester.tap(find.byTooltip('Account options'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(item));
  await tester.pumpAndSettle();
}

Future<void> _openCheck(WidgetTester tester, {String account = 'Bank'}) async {
  await _openAccount(tester, account);
  await _openMenu(tester, 'Check balance');
}

Future<void> _compare(
  WidgetTester tester,
  String balance, {
  String? reference,
}) async {
  await tester.enterText(field('Actual balance (RWF)'), balance);
  if (reference != null) {
    await tester.enterText(
      field('Where did this balance come from? (optional)'),
      reference,
    );
  }
  await tester.tap(find.widgetWithText(FilledButton, 'Compare'));
  await tester.pumpAndSettle();
}

void main() {
  group('entering the balance', () {
    testWidgets(
      'explains what to enter and shows what FinPilot currently calculates',
      (tester) async {
        await _start(tester);
        await _openCheck(tester);

        expect(find.text('Check Bank'), findsOneWidget);
        expect(
          find.textContaining('Enter the balance you can see'),
          findsOneWidget,
        );
        expect(
          find.text('FinPilot currently calculates RWF 100,000.'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'blank, decimal and non-numeric balances are rejected before anything is compared',
      (tester) async {
        final r = await _start(tester);
        await _openCheck(tester);

        for (final bad in ['', '12.5', 'abc', '--5', '5-']) {
          await _compare(tester, bad);
          expect(
            find.textContaining('Enter the balance as a whole number of RWF'),
            findsOneWidget,
            reason: 'input "$bad"',
          );
        }
        expect(r.f.reconciliation.previewCalls, isEmpty);
      },
    );

    testWidgets(
      'a failed comparison is reported and the entered balance is kept',
      (tester) async {
        final r = await _start(tester);
        await _openCheck(tester);
        r.f.ledger.failReads = true;

        await _compare(tester, '125,000');
        expect(find.textContaining('Cannot reach FinPilot'), findsOneWidget);
        expect(find.text('125,000'), findsOneWidget);
        expect(find.text('Compare'), findsOneWidget);
      },
    );
  });

  group('reviewing before confirming', () {
    testWidgets(
      'a higher balance shows the positive difference and writes nothing yet',
      (tester) async {
        final r = await _start(tester);
        await _openCheck(tester);
        final entriesBefore = r.f.ledger.entryCount;

        await _compare(tester, '125,000');

        expect(find.text('FinPilot calculates'), findsOneWidget);
        expect(find.text('RWF 100,000'), findsOneWidget);
        expect(find.text('RWF 125,000'), findsOneWidget);
        expect(find.text('+RWF 25,000'), findsWidgets);
        expect(
          find.textContaining('adds a balance adjustment of +RWF 25,000'),
          findsOneWidget,
        );
        expect(
          find.textContaining('not counted as income or spending'),
          findsOneWidget,
        );
        expect(
          find.widgetWithText(FilledButton, 'Confirm adjustment'),
          findsOneWidget,
        );

        expect(r.f.reconciliation.previewCalls, hasLength(1));
        expect(
          r.f.reconciliation.confirmCalls,
          isEmpty,
          reason: 'a preview must not confirm',
        );
        expect(
          r.f.ledger.entryCount,
          entriesBefore,
          reason: 'nothing is written until confirmed',
        );
        expect(r.f.ledger.runs, isEmpty);
      },
    );

    testWidgets('a lower balance shows a negative difference', (tester) async {
      await _start(tester);
      await _openCheck(tester);

      await _compare(tester, '90,000');

      expect(find.text('-RWF 10,000'), findsWidgets);
      expect(
        find.textContaining('adds a balance adjustment of -RWF 10,000'),
        findsOneWidget,
      );
    });

    testWidgets(
      'a matching balance offers to record the check without changing anything',
      (tester) async {
        await _start(tester);
        await _openCheck(tester);

        await _compare(tester, '100000');

        expect(find.textContaining('The balances match'), findsOneWidget);
        expect(
          find.widgetWithText(FilledButton, 'Record check'),
          findsOneWidget,
        );
        expect(
          find.widgetWithText(FilledButton, 'Confirm adjustment'),
          findsNothing,
        );
      },
    );

    testWidgets(
      'an overdrawn account can be checked against a negative balance',
      (tester) async {
        final r = await _start(
          tester,
          seed: (f, _) {
            final cash = f.ledger.addAccount('Cash', type: _cash);
            f.ledger.seedEntry(
              cash,
              TransactionType.expense,
              500,
              DateTime(2026, 11, 2),
            );
          },
        );
        await _openCheck(tester, account: 'Cash');
        expect(
          find.text('FinPilot currently calculates -RWF 500.'),
          findsOneWidget,
        );

        await _compare(tester, '-500');
        expect(r.f.reconciliation.previewCalls.single.observed, -500);
        expect(find.textContaining('The balances match'), findsOneWidget);
      },
    );

    testWidgets(
      '"Change the amount" goes back with the value kept, and a new comparison replaces the old',
      (tester) async {
        final r = await _start(tester);
        await _openCheck(tester);
        await _compare(tester, '125,000');

        await tester.tap(find.text('Change the amount'));
        await tester.pumpAndSettle();
        expect(find.text('125,000'), findsOneWidget);

        await _compare(tester, '110,000');
        expect(
          find.textContaining('adds a balance adjustment of +RWF 10,000'),
          findsOneWidget,
        );
        expect(r.f.reconciliation.previewCalls.map((c) => c.observed), [
          125000,
          110000,
        ]);
        expect(r.f.reconciliation.confirmCalls, isEmpty);
      },
    );
  });

  group('confirming', () {
    testWidgets(
      'an adjustment is recorded against the previewed balance, and the account updates',
      (tester) async {
        final r = await _start(tester);
        await _openCheck(tester);
        await _compare(tester, '125,000', reference: '  Bank app, 1 Dec  ');

        await tester.tap(
          find.widgetWithText(FilledButton, 'Confirm adjustment'),
        );
        await tester.pumpAndSettle();

        final call = r.f.reconciliation.confirmCalls.single;
        expect(call.observed, 125000);
        expect(
          call.expected,
          100000,
          reason: 'confirmed against the balance the person was shown',
        );
        expect(
          call.reference,
          '  Bank app, 1 Dec  ',
        ); // trimming is the repository\'s job
        expect(find.text('Balance updated'), findsOneWidget);
        expect(
          find.textContaining('An adjustment of +RWF 25,000 was recorded'),
          findsOneWidget,
        );
        expect(r.f.ledger.balanceOf(r.bankId), 125000);

        await tester.tap(find.widgetWithText(FilledButton, 'Done'));
        await tester.pumpAndSettle();
        expect(find.text('RWF 125,000'), findsOneWidget);
        expect(find.textContaining('Last checked'), findsOneWidget);
      },
    );

    testWidgets('a matching check is recorded but books no adjustment', (
      tester,
    ) async {
      final r = await _start(tester);
      await _openCheck(tester);
      await _compare(tester, '100000');
      final entriesBefore = r.f.ledger.entryCount;

      await tester.tap(find.widgetWithText(FilledButton, 'Record check'));
      await tester.pumpAndSettle();

      expect(find.text('Balance confirmed'), findsOneWidget);
      expect(r.f.ledger.entryCount, entriesBefore);
      expect(r.f.ledger.runs.single.status, ReconciliationStatus.reconciled);
    });

    testWidgets(
      'if the account changed after the preview, nothing is booked and a refreshed comparison is shown',
      (tester) async {
        final r = await _start(tester);
        await _openCheck(tester);
        await _compare(tester, '125,000');
        final entriesBefore = r.f.ledger.entryCount;

        // Someone posts an expense after the comparison was shown (another device, an import ...).
        r.f.ledger.beforeConfirm = () {
          r.f.ledger.beforeConfirm = null;
          r.f.ledger.seedEntry(
            r.bankId,
            TransactionType.expense,
            1000,
            DateTime.now(),
          );
        };
        await tester.tap(
          find.widgetWithText(FilledButton, 'Confirm adjustment'),
        );
        await tester.pumpAndSettle();

        expect(
          find.textContaining('changed while you were checking'),
          findsOneWidget,
        );
        expect(find.text('Balance updated'), findsNothing);
        expect(
          r.f.ledger.runs,
          isEmpty,
          reason: 'a stale confirmation records nothing',
        );
        expect(
          r.f.ledger.entryCount,
          entriesBefore + 1,
          reason: 'only the new expense exists',
        );
        expect(
          find.text('RWF 99,000'),
          findsOneWidget,
          reason: 'the comparison now uses the new balance',
        );
        expect(
          find.textContaining('adds a balance adjustment of +RWF 26,000'),
          findsOneWidget,
        );

        await tester.tap(
          find.widgetWithText(FilledButton, 'Confirm adjustment'),
        );
        await tester.pumpAndSettle();

        final calls = r.f.reconciliation.confirmCalls;
        expect(calls, hasLength(2));
        expect(calls[0].expected, 100000);
        expect(calls[1].expected, 99000);
        expect(
          calls[1].operationId,
          isNot(calls[0].operationId),
          reason: 'a new comparison gets a new operation id',
        );
        expect(r.f.ledger.balanceOf(r.bankId), 125000);
        expect(r.f.ledger.runs, hasLength(1));
      },
    );

    testWidgets(
      'retrying after a dropped connection reuses the same operation id, so the check is recorded once',
      (tester) async {
        final r = await _start(tester);
        await _openCheck(tester);
        await _compare(tester, '125,000');

        r.f.ledger.nextWriteFailure = const DataFailure(
          DataFailureCode.network,
          'Cannot reach FinPilot. Check your connection and try again.',
        );
        await tester.tap(
          find.widgetWithText(FilledButton, 'Confirm adjustment'),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('Cannot reach FinPilot'), findsOneWidget);
        expect(find.text('Balance updated'), findsNothing);

        await tester.tap(
          find.widgetWithText(FilledButton, 'Confirm adjustment'),
        );
        await tester.pumpAndSettle();

        final calls = r.f.reconciliation.confirmCalls;
        expect(calls, hasLength(2));
        expect(calls[1].operationId, calls[0].operationId);
        expect(r.f.ledger.runs, hasLength(1));
        expect(r.f.ledger.balanceOf(r.bankId), 125000);
        expect(find.text('Balance updated'), findsOneWidget);
      },
    );

    testWidgets(
      'if the server says the operation id was used for something else, the form warns and switches id',
      (tester) async {
        final r = await _start(tester);
        await _openCheck(tester);
        await _compare(tester, '125,000');

        r.f.ledger.nextWriteFailure = const DataFailure(
          DataFailureCode.idempotencyReused,
          'This entry may already have been saved. Check Activity before trying again.',
        );
        await tester.tap(
          find.widgetWithText(FilledButton, 'Confirm adjustment'),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining('may already have been saved'),
          findsOneWidget,
        );

        await tester.tap(
          find.widgetWithText(FilledButton, 'Confirm adjustment'),
        );
        await tester.pumpAndSettle();
        final ids = r.f.reconciliation.confirmCalls
            .map((c) => c.operationId)
            .toList();
        expect(ids[1], isNot(ids[0]));
      },
    );
  });

  group('history', () {
    testWidgets('an account with no checks says so', (tester) async {
      await _start(tester);
      await _openAccount(tester, 'Bank');
      await _openMenu(tester, 'Balance checks');
      expect(find.textContaining('No balance checks yet'), findsOneWidget);
    });

    testWidgets(
      'lists checks newest first with the adjustment, source, reference and what FinPilot had',
      (tester) async {
        final r = await _start(tester);
        await _openCheck(tester);
        await _compare(tester, '125,000', reference: 'Bank app');
        await tester.tap(
          find.widgetWithText(FilledButton, 'Confirm adjustment'),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Done'));
        await tester.pumpAndSettle();

        await _openMenu(tester, 'Check balance');
        await _compare(tester, '125,000');
        await tester.tap(find.widgetWithText(FilledButton, 'Record check'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Done'));
        await tester.pumpAndSettle();

        await _openMenu(tester, 'Balance checks');
        expect(r.f.ledger.runs, hasLength(2));

        final tiles = tester
            .widgetList<ListTile>(find.byType(ListTile))
            .toList();
        final titles = tiles.map((t) => (t.title as Text).data).toList();
        expect(titles, [
          'Matched',
          'Adjusted by +RWF 25,000',
        ], reason: 'newest first');
        expect(find.textContaining('Checked by you'), findsNWidgets(2));
        expect(find.textContaining('Bank app'), findsOneWidget);
        expect(find.textContaining('FinPilot had RWF 100,000'), findsOneWidget);
      },
    );

    testWidgets('only the opened account\'s checks are listed', (tester) async {
      final r = await _start(
        tester,
        seed: (f, _) => f.ledger.addAccount('Cash', type: _cash),
      );
      await _openCheck(tester);
      await _compare(tester, '100000');
      await tester.tap(find.widgetWithText(FilledButton, 'Record check'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Done'));
      await tester.pumpAndSettle();
      expect(r.f.ledger.runs, hasLength(1));

      await tester.pageBack();
      await tester.pumpAndSettle();
      await _openAccount(tester, 'Cash');
      await _openMenu(tester, 'Balance checks');
      expect(find.textContaining('No balance checks yet'), findsOneWidget);
    });

    testWidgets('a history that cannot be loaded offers a retry', (
      tester,
    ) async {
      final r = await _start(tester);
      // The account screen has already loaded the history by the time it is opened, so make loading
      // fail from the start (without breaking the account list) to see the error state.
      r.f.ledger.failHistory = true;
      await _openAccount(tester, 'Bank');
      await _openMenu(tester, 'Balance checks');
      expect(find.text('Balance checks could not be loaded.'), findsOneWidget);

      r.f.ledger.failHistory = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.textContaining('No balance checks yet'), findsOneWidget);
    });

    testWidgets(
      'an adjustment shows in the account activity with its sign and no spending or income label',
      (tester) async {
        await _start(tester);
        await _openCheck(tester);
        await _compare(tester, '90,000');
        await tester.tap(
          find.widgetWithText(FilledButton, 'Confirm adjustment'),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Done'));
        await tester.pumpAndSettle();

        expect(
          find.text('Verified balance reconciliation adjustment'),
          findsOneWidget,
        );
        expect(find.text('-RWF 10,000'), findsWidgets);
        expect(
          find.textContaining('Balance adjustment'),
          findsOneWidget,
          reason: 'the type label, not Income or Expense',
        );
      },
    );
  });

  group('while account deletion is pending (read-only)', () {
    testWidgets('checking is blocked but the history can still be read', (
      tester,
    ) async {
      await _start(
        tester,
        profile: _onboarded(deletion: FakeProfileRepository.scheduledDate),
      );
      await _openAccount(tester, 'Bank');
      await tester.tap(find.byTooltip('Account options'));
      await tester.pumpAndSettle();

      PopupMenuItem<String> item(String label) =>
          tester.widget<PopupMenuItem<String>>(
            find.widgetWithText(PopupMenuItem<String>, label),
          );
      expect(item('Check balance').enabled, isFalse);
      expect(item('Balance checks').enabled, isTrue);

      await tester.tap(find.text('Balance checks'));
      await tester.pumpAndSettle();
      expect(find.textContaining('No balance checks yet'), findsOneWidget);
    });
  });
}

const _cash = AccountType.cash;
