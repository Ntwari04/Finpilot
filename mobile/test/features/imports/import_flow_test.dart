import 'package:finpilot/core/errors/data_failure.dart';
import 'package:finpilot/features/accounts/domain/account.dart';
import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/profile/domain/profile_repository.dart';
import 'package:finpilot/features/imports/domain/csv_import.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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

const _statement =
    'Date,Description,Amount\n'
    '2026-11-01,Salary,500000\n'
    '2026-11-03,Market,-12500\n'
    '2026-11-05,Airtime,-2000\n';

/// A signed-in user with a Bank account holding RWF 100,000.
Future<({LedgerFixture f, String bankId})> _start(
  WidgetTester tester, {
  FakeProfileRepository? profile,
}) async {
  final f = LedgerFixture();
  final bankId = f.ledger.addAccount('Bank', opening: 100000);
  await pumpApp(
    tester,
    auth: FakeAuthRepository(initialUser: _user),
    profile: profile ?? _onboarded(),
    ledger: f,
  );
  return (f: f, bankId: bankId);
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _openAccount(WidgetTester tester, String name) async {
  await openTab(tester, 'Accounts');
  await tester.tap(find.text(name).first);
  await tester.pumpAndSettle();
}

Future<void> _menu(WidgetTester tester, String item) async {
  await tester.tap(find.byTooltip('Account options'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(item));
  await tester.pumpAndSettle();
}

Future<void> _openImport(WidgetTester tester) async {
  await _openAccount(tester, 'Bank');
  await _menu(tester, 'Import statement');
}

/// Picks [csv] and lands on the column-mapping step.
Future<void> _chooseFile(
  WidgetTester tester,
  LedgerFixture f,
  String csv, {
  String name = 'statement.csv',
}) async {
  f.picker.queue(name, csv);
  await tester.tap(find.text('Choose CSV file'));
  await tester.pumpAndSettle();
}

Future<void> _review(WidgetTester tester) =>
    _tapVisible(tester, find.widgetWithText(FilledButton, 'Review'));

Future<void> _importNow(WidgetTester tester, String label) =>
    _tapVisible(tester, find.widgetWithText(FilledButton, label));

void main() {
  group('choosing the file', () {
    testWidgets('explains what the file needs and shows an example', (
      tester,
    ) async {
      await _start(tester);
      await _openImport(tester);

      expect(
        find.textContaining('Export it as a CSV file first'),
        findsOneWidget,
      );
      expect(
        find.textContaining('A header row, then one transaction per row'),
        findsOneWidget,
      );
      expect(find.textContaining('2026-11-01,Salary,500000'), findsOneWidget);
      expect(find.text('Choose CSV file'), findsOneWidget);
    });

    testWidgets('the example can be copied', (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      await _start(tester);
      await _openImport(tester);
      await tester.tap(find.text('Copy example'));
      await tester.pumpAndSettle();

      expect(copied, kCsvExample);
      expect(find.text('Example copied.'), findsOneWidget);
    });

    testWidgets(
      'cancelling the file dialog changes nothing and shows no error',
      (tester) async {
        final r = await _start(tester);
        await _openImport(tester);
        r.f.picker.next = null;

        await tester.tap(find.text('Choose CSV file'));
        await tester.pumpAndSettle();

        expect(r.f.picker.calls, 1);
        expect(find.text('Choose CSV file'), findsOneWidget);
        expect(find.textContaining('could not'), findsNothing);
      },
    );

    testWidgets(
      'an empty file, a binary file and a one-column file each give a plain message and stay on this step',
      (tester) async {
        final r = await _start(tester);
        await _openImport(tester);

        await _chooseFile(tester, r.f, '');
        expect(find.text('The file is empty.'), findsOneWidget);

        await _chooseFile(
          tester,
          r.f,
          'Date,Amount\n2026-11-01,5\n\u0000\u0000',
        );
        expect(
          find.textContaining('does not look like a CSV text file'),
          findsOneWidget,
        );

        await _chooseFile(tester, r.f, 'Amount\n500\n600\n');
        expect(find.textContaining('Only one column'), findsOneWidget);
        expect(find.text('Choose CSV file'), findsOneWidget);
        expect(r.f.imports.dryRunCalls, isEmpty);
      },
    );

    testWidgets('a file over 2,000 rows is refused before anything is sent', (
      tester,
    ) async {
      final r = await _start(tester);
      await _openImport(tester);

      final rows = List.generate(
        2001,
        (i) => '2026-11-01,Row $i,${i + 1}',
      ).join('\n');
      await _chooseFile(tester, r.f, 'Date,Description,Amount\n$rows\n');

      expect(find.textContaining('at most 2,000 rows'), findsOneWidget);
      expect(r.f.imports.dryRunCalls, isEmpty);
    });

    testWidgets('a picker failure is reported without crashing', (
      tester,
    ) async {
      final r = await _start(tester);
      await _openImport(tester);
      r.f.picker.error = StateError('dialog failed');

      await tester.tap(find.text('Choose CSV file'));
      await tester.pumpAndSettle();

      expect(
        find.text('That file could not be opened. Try again.'),
        findsOneWidget,
      );
    });
  });

  group('mapping the columns', () {
    testWidgets('shows the file, the first rows and sensible guesses', (
      tester,
    ) async {
      final r = await _start(tester);
      await _openImport(tester);
      await _chooseFile(tester, r.f, _statement);

      expect(find.text('statement.csv'), findsOneWidget);
      expect(find.text('3 rows found'), findsOneWidget);
      expect(
        find.textContaining('Date  |  Description  |  Amount'),
        findsOneWidget,
      );
      expect(find.text('The first row is a header'), findsOneWidget);
      expect(find.text('Column 1: Date'), findsOneWidget);
      expect(find.text('Column 3: Amount'), findsOneWidget);
      expect(find.text('2026-11-30 (year-month-day)'), findsOneWidget);
    });

    testWidgets(
      'choosing no amount column is refused with a clear message and nothing is sent',
      (tester) async {
        final r = await _start(tester);
        await _openImport(tester);
        await _chooseFile(tester, r.f, _statement);

        await _tapVisible(tester, find.text('Column 3: Amount'));
        await _tapVisible(tester, find.text('None').last);
        await _review(tester);

        expect(find.text('Choose the amount column.'), findsOneWidget);
        expect(r.f.imports.dryRunCalls, isEmpty);
      },
    );

    testWidgets('one column cannot be both the date and the amount', (
      tester,
    ) async {
      final r = await _start(tester);
      await _openImport(tester);
      await _chooseFile(tester, r.f, _statement);

      await _tapVisible(tester, find.text('Column 3: Amount'));
      await _tapVisible(tester, find.text('Column 1: Date').last);
      await _review(tester);

      expect(find.textContaining('same column'), findsOneWidget);
      expect(r.f.imports.dryRunCalls, isEmpty);
    });

    testWidgets('"Choose a different file" goes back to the first step', (
      tester,
    ) async {
      final r = await _start(tester);
      await _openImport(tester);
      await _chooseFile(tester, r.f, _statement);

      await _tapVisible(tester, find.text('Choose a different file'));
      expect(find.text('Choose CSV file'), findsOneWidget);
    });

    testWidgets(
      'a dry-run failure is reported on this step and the choices are kept',
      (tester) async {
        final r = await _start(tester);
        await _openImport(tester);
        await _chooseFile(tester, r.f, _statement);
        r.f.ledger.failReads = true;

        await _review(tester);

        expect(find.textContaining('Cannot reach FinPilot'), findsOneWidget);
        expect(find.text('The first row is a header'), findsOneWidget);
        expect(r.f.imports.commitCalls, isEmpty);
      },
    );
  });

  group('reviewing and importing', () {
    testWidgets('the review shows what will happen and writes nothing yet', (
      tester,
    ) async {
      final r = await _start(tester);
      await _openImport(tester);
      await _chooseFile(tester, r.f, _statement);
      final entriesBefore = r.f.ledger.entryCount;

      await _review(tester);

      expect(find.text('3 rows read from statement.csv'), findsOneWidget);
      expect(find.text('Ready to import'), findsOneWidget);
      expect(find.text('Money in'), findsOneWidget);
      expect(find.text('RWF 500,000'), findsOneWidget);
      expect(find.text('RWF 14,500'), findsOneWidget);
      expect(
        find.widgetWithText(FilledButton, 'Import 3 transactions'),
        findsOneWidget,
      );

      expect(r.f.imports.dryRunCalls.single.rowCount, 3);
      expect(
        r.f.imports.commitCalls,
        isEmpty,
        reason: 'a review must not import',
      );
      expect(r.f.ledger.entryCount, entriesBefore);
    });

    testWidgets('confirming imports the rows and the account balance changes', (
      tester,
    ) async {
      final r = await _start(tester);
      await _openImport(tester);
      await _chooseFile(tester, r.f, _statement);
      await _review(tester);

      await _importNow(tester, 'Import 3 transactions');

      final commit = r.f.imports.commitCalls.single;
      expect(commit.rows.map((x) => x.row), [2, 3, 4]);
      expect(
        commit.allowPartial,
        isFalse,
        reason: 'nothing was skipped, so no consent was needed',
      );
      expect(commit.fileName, 'statement.csv');
      expect(commit.fileHash, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(find.text('Imported 3 transactions'), findsOneWidget);
      expect(r.f.ledger.balanceOf(r.bankId), 100000 + 500000 - 12500 - 2000);

      await _tapVisible(tester, find.widgetWithText(FilledButton, 'Done'));
      expect(find.text('RWF 585,500'), findsOneWidget);
      expect(find.text('Salary'), findsOneWidget);
    });

    testWidgets(
      'importing the same file again imports nothing and lists every row as already there',
      (tester) async {
        final r = await _start(tester);
        await _openImport(tester);
        await _chooseFile(tester, r.f, _statement);
        await _review(tester);
        await _importNow(tester, 'Import 3 transactions');
        await _tapVisible(tester, find.widgetWithText(FilledButton, 'Done'));
        final entries = r.f.ledger.entryCount;

        await _menu(tester, 'Import statement');
        await _chooseFile(tester, r.f, _statement);
        await _review(tester);

        expect(
          find.textContaining('This exact file was imported before'),
          findsOneWidget,
        );
        expect(find.textContaining('(3 new, 0 already there)'), findsOneWidget);
        expect(find.text('Rows already imported (3)'), findsOneWidget);
        expect(find.textContaining('nothing new to import'), findsOneWidget);
        expect(
          find.textContaining(RegExp(r'Import \d+ transaction')),
          findsNothing,
          reason: 'no import button',
        );
        expect(r.f.ledger.entryCount, entries);
        expect(r.f.imports.commitCalls, hasLength(1));
      },
    );

    testWidgets('an overlapping statement imports only the new rows', (
      tester,
    ) async {
      final r = await _start(tester);
      await _openImport(tester);
      await _chooseFile(tester, r.f, _statement);
      await _review(tester);
      await _importNow(tester, 'Import 3 transactions');
      await _tapVisible(tester, find.widgetWithText(FilledButton, 'Done'));

      await _menu(tester, 'Import statement');
      await _chooseFile(
        tester,
        r.f,
        'Date,Description,Amount\n2026-11-05,Airtime,-2000\n2026-11-09,Water bill,-8000\n',
        name: 'later.csv',
      );
      await _review(tester);

      expect(find.text('Rows already imported (1)'), findsOneWidget);
      expect(
        find.widgetWithText(FilledButton, 'Import 1 transaction'),
        findsOneWidget,
      );
      await _importNow(tester, 'Import 1 transaction');
      expect(find.text('Imported 1 transaction'), findsOneWidget);
      expect(
        find.textContaining('1 already in the account (skipped)'),
        findsOneWidget,
      );
    });

    testWidgets('two genuinely identical rows in one file are both imported', (
      tester,
    ) async {
      final r = await _start(tester);
      await _openImport(tester);
      await _chooseFile(
        tester,
        r.f,
        'Date,Description,Amount\n2026-11-03,Coffee,-1500\n2026-11-03,Coffee,-1500\n',
      );
      await _review(tester);

      expect(
        find.widgetWithText(FilledButton, 'Import 2 transactions'),
        findsOneWidget,
      );
      await _importNow(tester, 'Import 2 transactions');
      expect(r.f.ledger.balanceOf(r.bankId), 100000 - 3000);
    });

    testWidgets('separate money in and money out columns are understood', (
      tester,
    ) async {
      final r = await _start(tester);
      await _openImport(tester);
      await _chooseFile(
        tester,
        r.f,
        'Transaction Date,Narration,Debit,Credit\n01/11/2026,Salary,,"500,000"\n03/11/2026,Market,"12,500",\n',
      );
      expect(find.text('Money in column'), findsOneWidget);
      await _review(tester);

      expect(find.text('RWF 500,000'), findsOneWidget);
      expect(find.text('RWF 12,500'), findsOneWidget);
      await _importNow(tester, 'Import 2 transactions');
      expect(r.f.ledger.balanceOf(r.bankId), 100000 + 500000 - 12500);
    });

    testWidgets('changing the date format changes how the dates are read', (
      tester,
    ) async {
      final r = await _start(tester);
      await _openImport(tester);
      await _chooseFile(
        tester,
        r.f,
        'Date,Amount\n03/04/2026,500\n05/06/2026,600\n',
      );
      expect(
        find.text('30/11/2026 (day/month/year)'),
        findsOneWidget,
        reason: 'ambiguous dates default to day first',
      );

      await _tapVisible(tester, find.text('30/11/2026 (day/month/year)'));
      await _tapVisible(tester, find.text('11/30/2026 (month/day/year)').last);
      await _review(tester);
      await _importNow(tester, 'Import 2 transactions');

      expect(
        r.f.imports.commitCalls.single.rows.first.date,
        DateTime(2026, 3, 4),
      );
    });

    testWidgets('a file without a header row has its first row imported', (
      tester,
    ) async {
      final r = await _start(tester);
      await _openImport(tester);
      await _chooseFile(
        tester,
        r.f,
        '2026-11-01,Salary,500000\n2026-11-03,Market,-12500\n',
      );
      await _review(tester);

      expect(find.text('2 rows read from statement.csv'), findsOneWidget);
      await _importNow(tester, 'Import 2 transactions');
      expect(r.f.imports.commitCalls.single.rows.first.row, 1);
    });
  });

  group('rows that cannot be imported', () {
    const withBadRow =
        'Date,Description,Amount\n'
        '2026-11-01,Good one,1000\n'
        '2026-02-31,Impossible date,500\n'
        '2026-11-03,Good two,-200\n';

    testWidgets(
      'they are listed with their line and reason, and importing the rest needs explicit consent',
      (tester) async {
        final r = await _start(tester);
        await _openImport(tester);
        await _chooseFile(tester, r.f, withBadRow);
        await _review(tester);

        expect(find.text('Cannot be imported'), findsOneWidget);
        expect(find.text('Rows that cannot be imported (1)'), findsOneWidget);
        expect(find.textContaining('Row 3:'), findsOneWidget);
        expect(find.textContaining('real calendar date'), findsOneWidget);

        final button = find.widgetWithText(
          FilledButton,
          'Import 2 transactions',
        );
        expect(
          tester.widget<FilledButton>(button).onPressed,
          isNull,
          reason: 'disabled until the person agrees',
        );
        expect(r.f.imports.commitCalls, isEmpty);

        await _tapVisible(
          tester,
          find.textContaining('skip the 1 that cannot be imported'),
        );
        expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
        await _importNow(tester, 'Import 2 transactions');

        final commit = r.f.imports.commitCalls.single;
        expect(commit.allowPartial, isTrue);
        expect(commit.rows.map((x) => x.row), [
          2,
          4,
        ], reason: 'the bad row is not sent');
        expect(
          find.textContaining('1 could not be imported (skipped)'),
          findsOneWidget,
        );
        expect(r.f.ledger.balanceOf(r.bankId), 100000 + 1000 - 200);
      },
    );

    testWidgets(
      'a file where nothing can be read says so and offers no import',
      (tester) async {
        final r = await _start(tester);
        await _openImport(tester);
        await _chooseFile(tester, r.f, 'Date,Amount\nsoon,100\nlater,200\n');
        await _review(tester);

        expect(
          find.textContaining('No rows could be read with these settings'),
          findsOneWidget,
        );
        expect(find.text('Rows that cannot be imported (2)'), findsOneWidget);
        expect(
          find.textContaining(RegExp(r'Import \d+ transaction')),
          findsNothing,
        );
        expect(
          r.f.imports.dryRunCalls,
          isEmpty,
          reason: 'nothing to check with the server',
        );
      },
    );

    testWidgets(
      'a row the server refuses is shown too, and also needs consent',
      (tester) async {
        final r = await _start(tester);
        r.f.imports.forceReject[3] = 'invalid_amount';
        await _openImport(tester);
        await _chooseFile(tester, r.f, _statement);
        await _review(tester);

        expect(
          find.textContaining('Row 3: The amount is not valid.'),
          findsOneWidget,
        );
        final button = find.widgetWithText(
          FilledButton,
          'Import 2 transactions',
        );
        expect(tester.widget<FilledButton>(button).onPressed, isNull);
        await _tapVisible(
          tester,
          find.textContaining('skip the 1 that cannot be imported'),
        );
        await _importNow(tester, 'Import 2 transactions');
        expect(r.f.imports.commitCalls.single.allowPartial, isTrue);
      },
    );

    testWidgets('the list of problems is capped, with the rest counted', (
      tester,
    ) async {
      final r = await _start(tester);
      await _openImport(tester);
      final bad = List.generate(30, (i) => 'nope,$i').join('\n');
      await _chooseFile(tester, r.f, 'Date,Amount\n2026-11-01,5\n$bad\n');
      await _review(tester);

      expect(find.text('Rows that cannot be imported (30)'), findsOneWidget);
      expect(find.text('…and 5 more'), findsOneWidget);
    });
  });

  group('retries and failures', () {
    testWidgets(
      'retrying after a dropped connection reuses the operation id, so the file is imported once',
      (tester) async {
        final r = await _start(tester);
        await _openImport(tester);
        await _chooseFile(tester, r.f, _statement);
        await _review(tester);

        r.f.ledger.nextWriteFailure = const DataFailure(
          DataFailureCode.network,
          'Cannot reach FinPilot. Check your connection and try again.',
        );
        await _importNow(tester, 'Import 3 transactions');
        expect(find.textContaining('Cannot reach FinPilot'), findsOneWidget);
        expect(find.text('Imported 3 transactions'), findsNothing);

        await _importNow(tester, 'Import 3 transactions');

        final calls = r.f.imports.commitCalls;
        expect(calls, hasLength(2));
        expect(calls[1].operationId, calls[0].operationId);
        expect(r.f.imports.batches, hasLength(1));
        expect(r.f.ledger.balanceOf(r.bankId), 100000 + 500000 - 12500 - 2000);
        expect(find.text('Imported 3 transactions'), findsOneWidget);
      },
    );

    testWidgets('a new review gets a new operation id', (tester) async {
      final r = await _start(tester);
      await _openImport(tester);
      await _chooseFile(tester, r.f, _statement);
      await _review(tester);
      r.f.ledger.nextWriteFailure = const DataFailure(
        DataFailureCode.network,
        'Cannot reach FinPilot. Check your connection and try again.',
      );
      await _importNow(tester, 'Import 3 transactions');

      await _tapVisible(tester, find.text('Change the columns'));
      await _review(tester);
      await _importNow(tester, 'Import 3 transactions');

      final ids = r.f.imports.commitCalls.map((c) => c.operationId).toList();
      expect(ids[1], isNot(ids[0]));
    });

    testWidgets(
      'if the server says the id was used for something else, the screen warns and switches id',
      (tester) async {
        final r = await _start(tester);
        await _openImport(tester);
        await _chooseFile(tester, r.f, _statement);
        await _review(tester);

        r.f.ledger.nextWriteFailure = const DataFailure(
          DataFailureCode.idempotencyReused,
          'This entry may already have been saved. Check Activity before trying again.',
        );
        await _importNow(tester, 'Import 3 transactions');
        expect(
          find.textContaining('may already have been saved'),
          findsOneWidget,
        );

        await _importNow(tester, 'Import 3 transactions');
        final ids = r.f.imports.commitCalls.map((c) => c.operationId).toList();
        expect(ids[1], isNot(ids[0]));
      },
    );

    testWidgets('a failure leaves the account untouched', (tester) async {
      final r = await _start(tester);
      await _openImport(tester);
      await _chooseFile(tester, r.f, _statement);
      await _review(tester);
      r.f.ledger.nextWriteFailure = const DataFailure(
        DataFailureCode.readOnly,
        'Your account is scheduled for deletion and is read-only.',
      );

      await _importNow(tester, 'Import 3 transactions');

      expect(find.textContaining('read-only'), findsOneWidget);
      expect(r.f.ledger.balanceOf(r.bankId), 100000);
      expect(r.f.imports.batches, isEmpty);
    });
  });

  group('import history', () {
    testWidgets('an account with no imports says so', (tester) async {
      await _start(tester);
      await _openAccount(tester, 'Bank');
      await _menu(tester, 'Imports');
      expect(find.textContaining('No imports yet'), findsOneWidget);
    });

    testWidgets('lists each import with its counts, newest first', (
      tester,
    ) async {
      final r = await _start(tester);
      await _openImport(tester);
      await _chooseFile(tester, r.f, _statement, name: 'november.csv');
      await _review(tester);
      await _importNow(tester, 'Import 3 transactions');
      await _tapVisible(tester, find.widgetWithText(FilledButton, 'Done'));

      await _menu(tester, 'Import statement');
      await _chooseFile(
        tester,
        r.f,
        'Date,Description,Amount\n2026-11-05,Airtime,-2000\n2026-11-09,Water,-8000\nbad,row\n',
        name: 'later.csv',
      );
      await _review(tester);
      await _tapVisible(
        tester,
        find.textContaining('skip the 1 that cannot be imported'),
      );
      await _importNow(tester, 'Import 1 transaction');
      await _tapVisible(tester, find.widgetWithText(FilledButton, 'Done'));

      await _menu(tester, 'Imports');
      final titles = tester
          .widgetList<ListTile>(find.byType(ListTile))
          .map((t) => (t.title as Text).data)
          .toList();
      expect(titles, ['later.csv', 'november.csv']);
      expect(
        find.textContaining('1 imported · 1 already there'),
        findsOneWidget,
      );
      expect(find.textContaining('3 imported'), findsOneWidget);
    });

    testWidgets('a history that cannot be loaded offers a retry', (
      tester,
    ) async {
      final r = await _start(tester);
      r.f.imports.failHistory = true;
      await _openAccount(tester, 'Bank');
      await _menu(tester, 'Imports');
      expect(find.text('Imports could not be loaded.'), findsOneWidget);

      r.f.imports.failHistory = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.textContaining('No imports yet'), findsOneWidget);
    });

    testWidgets('only the opened account\'s imports are listed', (
      tester,
    ) async {
      final r = await _start(tester);
      r.f.ledger.addAccount('Cash', type: AccountType.cash);
      await _openImport(tester);
      await _chooseFile(tester, r.f, _statement);
      await _review(tester);
      await _importNow(tester, 'Import 3 transactions');
      await _tapVisible(tester, find.widgetWithText(FilledButton, 'Done'));
      await tester.pageBack();
      await tester.pumpAndSettle();

      await _openAccount(tester, 'Cash');
      await _menu(tester, 'Imports');
      expect(find.textContaining('No imports yet'), findsOneWidget);
    });
  });

  group('while account deletion is pending (read-only)', () {
    testWidgets('importing is blocked but the history can still be read', (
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
      expect(item('Import statement').enabled, isFalse);
      expect(item('Imports').enabled, isTrue);

      await tester.tap(find.text('Imports'));
      await tester.pumpAndSettle();
      expect(find.textContaining('No imports yet'), findsOneWidget);
    });
  });
}
