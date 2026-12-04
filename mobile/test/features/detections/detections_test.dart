import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/profile/domain/profile_repository.dart';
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

void main() {
  Future<LedgerFixture> start(
    WidgetTester tester, {
    void Function(LedgerFixture f)? seed,
    DateTime? deletion,
    bool open = true,
  }) async {
    final f = LedgerFixture();
    f.ledger.addAccount('Bank', opening: 500000);
    f.ledger.addAccount('Cash', opening: 20000);
    seed?.call(f);
    await pumpApp(
      tester,
      auth: FakeAuthRepository(initialUser: _user),
      profile: _onboarded(deletion: deletion),
      ledger: f,
    );
    await openTab(tester, 'Plan');
    if (open) {
      await tester.tap(find.text('Detected transactions'));
      await tester.pumpAndSettle();
    }
    return f;
  }

  testWidgets('nothing appears on the Plan tab while nothing is waiting', (
    tester,
  ) async {
    await start(tester, open: false);
    expect(find.text('Detected transactions'), findsNothing);
  });

  testWidgets(
    'a waiting item shows on the Plan tab and says it is not in the balance',
    (tester) async {
      await start(
        tester,
        open: false,
        seed: (f) => f.detections.add(amount: 12000),
      );
      expect(find.text('Detected transactions'), findsOneWidget);
      expect(
        find.text('1 is waiting for you. It is not in your balance yet.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'the screen lists waiting items with direction, amount and a not-yet note',
    (tester) async {
      await start(
        tester,
        seed: (f) {
          f.detections.add(amount: 12000);
          f.detections.add(amount: 50000, counterparty: null, incoming: true);
        },
      );
      expect(find.text('Market'), findsOneWidget);
      expect(find.text('Mobile money'), findsOneWidget);
      expect(find.textContaining('Money out'), findsOneWidget);
      expect(find.textContaining('Money in'), findsOneWidget);
      expect(find.text('Not in your balance yet.'), findsNWidgets(2));
      expect(find.textContaining('never stored'), findsOneWidget);
    },
  );

  testWidgets('adding asks which account, then posts once with that account', (
    tester,
  ) async {
    final f = await start(tester, seed: (f) => f.detections.add(amount: 12000));
    await tester.tap(find.text('Add as entry'));
    await tester.pumpAndSettle();
    expect(find.text('Which account paid it?'), findsOneWidget);
    await tester.tap(find.text('Cash'));
    await tester.pumpAndSettle();
    expect(f.detections.confirmed, hasLength(1));
    expect(f.detections.confirmed.single.id, 'det-1');
    expect(f.detections.confirmed.single.accountId, isNotEmpty);
    expect(find.text('Added to Cash.'), findsOneWidget);
    expect(find.text('Add as entry'), findsNothing);
    await tester.tap(find.text('Added'));
    await tester.pumpAndSettle();
    expect(find.text('Added as an entry.'), findsOneWidget);
  });

  testWidgets('an incoming item asks which account received it', (
    tester,
  ) async {
    await start(
      tester,
      seed: (f) => f.detections.add(amount: 50000, incoming: true),
    );
    await tester.tap(find.text('Add as entry'));
    await tester.pumpAndSettle();
    expect(find.text('Which account received it?'), findsOneWidget);
  });

  testWidgets('closing the account choice adds nothing', (tester) async {
    final f = await start(tester, seed: (f) => f.detections.add(amount: 12000));
    await tester.tap(find.text('Add as entry'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(f.detections.confirmed, isEmpty);
    expect(find.text('Add as entry'), findsOneWidget);
  });

  testWidgets('a failed add keeps the item waiting and shows the reason', (
    tester,
  ) async {
    final f = await start(tester, seed: (f) => f.detections.add(amount: 12000));
    f.detections.failConfirm = true;
    await tester.tap(find.text('Add as entry'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bank'));
    await tester.pumpAndSettle();
    expect(find.text('Offline.'), findsOneWidget);
    expect(find.text('Add as entry'), findsOneWidget);
    expect(f.detections.confirmed, isEmpty);
  });

  testWidgets('dismissing changes nothing and lists it under Dismissed', (
    tester,
  ) async {
    final f = await start(tester, seed: (f) => f.detections.add(amount: 12000));
    await tester.tap(find.text('Dismiss'));
    await tester.pumpAndSettle();
    expect(f.detections.dismissed, ['det-1']);
    expect(f.detections.confirmed, isEmpty);
    expect(find.text('Dismissed. Nothing was changed.'), findsOneWidget);
    expect(find.textContaining('Nothing is waiting'), findsOneWidget);
    await tester.tap(find.text('Dismissed').first);
    await tester.pumpAndSettle();
    expect(
      find.text('You dismissed this. Nothing was changed.'),
      findsOneWidget,
    );
  });

  testWidgets('while deletion is pending the buttons are disabled', (
    tester,
  ) async {
    await start(
      tester,
      deletion: DateTime(2027, 1, 1),
      seed: (f) => f.detections.add(amount: 12000),
    );
    final add = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Add as entry'),
    );
    expect(add.onPressed, isNull);
    final dismiss = tester.widget<TextButton>(
      find.widgetWithText(TextButton, 'Dismiss'),
    );
    expect(dismiss.onPressed, isNull);
  });

  testWidgets('a failed load can be retried', (tester) async {
    final f = await start(tester, seed: (f) => f.detections.add(amount: 12000));
    f.detections.failList = true;
    await tester.tap(find.text('Dismissed'));
    await tester.pumpAndSettle();
    expect(
      find.text('Detected transactions could not be loaded.'),
      findsOneWidget,
    );
    f.detections.failList = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('Nothing dismissed.'), findsOneWidget);
  });

  testWidgets(
    'offline, adding explains why and works again once the connection is back',
    (tester) async {
      final f = await start(
        tester,
        seed: (f) => f.detections.add(amount: 12000),
      );
      f.accountsRepoFail(true);
      await tester.tap(find.text('Add as entry'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('accounts could not be loaded'),
        findsOneWidget,
      );
      expect(find.text('Which account paid it?'), findsNothing);
      expect(f.detections.confirmed, isEmpty);
      f.accountsRepoFail(false);
      await tester.pump(const Duration(seconds: 5));
      await tester.tap(find.text('Add as entry'));
      await tester.pumpAndSettle();
      expect(find.text('Which account paid it?'), findsOneWidget);
    },
  );

  testWidgets('pulling down on the Plan tab brings in newly detected items', (
    tester,
  ) async {
    final f = await start(tester, open: false);
    expect(find.text('Detected transactions'), findsNothing);
    f.detections.add(amount: 12000);
    await tester.fling(find.byType(ListView).first, const Offset(0, 400), 1000);
    await tester.pumpAndSettle();
    expect(find.text('Detected transactions'), findsOneWidget);
  });
}
