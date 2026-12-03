import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/profile/domain/profile_repository.dart';
import 'package:finpilot/features/transactions/domain/ledger.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fake_ledger.dart';
import '../../support/fakes.dart';
import '../../support/pump_app.dart';

const _user = AuthUser(id: 'user-1', email: 'aline@example.rw');
const _food = Category(
  id: 'cat-food',
  name: 'Food',
  kind: CategoryKind.expense,
);
const _transport = Category(
  id: 'cat-transport',
  name: 'Transport',
  kind: CategoryKind.expense,
);
const _salary = Category(
  id: 'cat-salary',
  name: 'Salary',
  kind: CategoryKind.income,
);
const _gifts = Category(
  id: 'cat-gifts',
  name: 'Gifts received',
  kind: CategoryKind.income,
);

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
  }) async {
    final f = LedgerFixture();
    f.ledger.addAccount('Bank', opening: 500000);
    f.ledger.categoryList = const [_food, _transport, _salary, _gifts];
    seed?.call(f);
    await pumpApp(
      tester,
      auth: FakeAuthRepository(initialUser: _user),
      profile: _onboarded(deletion: deletion),
      ledger: f,
    );
    await openTab(tester, 'Plan');
    await tester.tap(find.text('AI Manager'));
    await tester.pumpAndSettle();
    return f;
  }

  void marketSuggestion(LedgerFixture f, {bool stale = false}) => f.ai.add(
    description: 'Market',
    amount: 6000,
    suggestedCategoryId: 'cat-food',
    suggestedCategoryName: 'Food',
    stale: stale,
  );

  testWidgets('opens from the Plan tab and says it only suggests', (
    tester,
  ) async {
    await start(tester);
    expect(find.text('Suggestions only'), findsOneWidget);
    expect(find.textContaining('never moves money'), findsOneWidget);
    expect(
      find.textContaining('Nothing happens until you approve'),
      findsOneWidget,
    );
  });

  testWidgets('says plainly when there is nothing to review', (tester) async {
    await start(tester);
    expect(find.textContaining('Nothing to review'), findsOneWidget);
  });

  testWidgets('shows the entry, the suggestion and the reason', (tester) async {
    await start(tester, seed: marketSuggestion);
    expect(find.text('Market'), findsOneWidget);
    expect(find.text('RWF 6,000'), findsOneWidget);
    expect(find.text('Suggestion: Food'), findsOneWidget);
    expect(find.text('Quite sure (75%)'), findsNothing);
    expect(find.text('Fairly sure (75%)'), findsOneWidget);
    expect(
      find.text('You put all 3 earlier entries described as "Market" in Food.'),
      findsOneWidget,
    );
    expect(find.text('Based on 3 earlier entries.'), findsOneWidget);
    expect(find.text('Put in Food'), findsOneWidget);
  });

  testWidgets('confidence is put in words, never as a promise', (tester) async {
    await start(
      tester,
      seed: (f) {
        f.ai.add(
          description: 'High',
          amount: 100,
          suggestedCategoryId: 'cat-food',
          suggestedCategoryName: 'Food',
          confidence: 90,
        );
        f.ai.add(
          description: 'Low',
          amount: 100,
          suggestedCategoryId: 'cat-food',
          suggestedCategoryName: 'Food',
          confidence: 60,
          evidence: 1,
        );
      },
    );
    expect(find.text('Quite sure (90%)'), findsOneWidget);
    expect(find.text('Not very sure (60%)'), findsOneWidget);
    expect(find.text('Based on 1 earlier entry.'), findsOneWidget);
  });

  group('looking for suggestions', () {
    testWidgets('finds new ones', (tester) async {
      await start(
        tester,
        seed: (f) => f.ai.addWhenFound(
          description: 'Bus',
          amount: 700,
          suggestedCategoryId: 'cat-transport',
          suggestedCategoryName: 'Transport',
        ),
      );
      expect(find.text('Bus'), findsNothing);
      await tester.tap(find.text('Look for suggestions'));
      await tester.pumpAndSettle();
      expect(find.text('Found 1 new suggestion.'), findsOneWidget);
      expect(find.text('Suggestion: Transport'), findsOneWidget);
    });

    testWidgets('says when there is nothing new', (tester) async {
      final f = await start(tester);
      await tester.tap(find.text('Look for suggestions'));
      await tester.pumpAndSettle();
      expect(find.text('No new suggestions.'), findsOneWidget);
      expect(f.ai.findCalls, 1);
    });

    testWidgets('reports a failure and keeps what was there', (tester) async {
      final f = await start(tester, seed: marketSuggestion);
      f.ai.failFind = true;
      await tester.tap(find.text('Look for suggestions'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Cannot reach FinPilot. Check your connection and try again.',
        ),
        findsOneWidget,
      );
      expect(find.text('Suggestion: Food'), findsOneWidget);
    });
  });

  group('approving', () {
    testWidgets('puts the entry in the suggested category', (tester) async {
      final f = await start(tester, seed: marketSuggestion);
      await tester.tap(find.text('Put in Food'));
      await tester.pumpAndSettle();
      expect(f.ai.decisions.single.approve, isTrue);
      expect(f.ai.decisions.single.categoryId, isNull);
      expect(find.text('Category updated.'), findsOneWidget);
      expect(find.text('Suggestion: Food'), findsNothing);
      await tester.tap(find.text('Approved'));
      await tester.pumpAndSettle();
      expect(find.text('Put in Food.'), findsOneWidget);
    });

    testWidgets('nothing is decided until a button is tapped', (tester) async {
      final f = await start(tester, seed: marketSuggestion);
      await tester.pump(const Duration(seconds: 2));
      expect(f.ai.decisions, isEmpty);
      expect(find.text('Suggestion: Food'), findsOneWidget);
    });

    testWidgets('another category can be chosen instead', (tester) async {
      final f = await start(tester, seed: marketSuggestion);
      await tester.tap(find.text('Choose another'));
      await tester.pumpAndSettle();
      expect(find.text('Transport'), findsOneWidget);
      expect(find.text('Food'), findsNothing);
      expect(find.text('Salary'), findsNothing);
      await tester.tap(find.text('Transport'));
      await tester.pumpAndSettle();
      expect(f.ai.decisions.single.categoryId, 'cat-transport');
      await tester.tap(find.text('Approved'));
      await tester.pumpAndSettle();
      expect(find.text('Put in Transport.'), findsOneWidget);
    });

    testWidgets('an income entry is offered only income categories', (
      tester,
    ) async {
      await start(
        tester,
        seed: (f) => f.ai.add(
          description: 'Pay',
          amount: 200000,
          suggestedCategoryId: 'cat-salary',
          suggestedCategoryName: 'Salary',
          income: true,
        ),
      );
      await tester.tap(find.text('Choose another'));
      await tester.pumpAndSettle();
      expect(find.text('Gifts received'), findsOneWidget);
      expect(find.text('Transport'), findsNothing);
    });

    testWidgets('a failure is shown and the suggestion stays', (tester) async {
      final f = await start(tester, seed: marketSuggestion);
      f.ai.failDecide = true;
      await tester.tap(find.text('Put in Food'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Cannot reach FinPilot. Check your connection and try again.',
        ),
        findsOneWidget,
      );
      expect(find.text('Suggestion: Food'), findsOneWidget);
    });
  });

  group('dismissing', () {
    testWidgets('changes nothing and moves it to Dismissed', (tester) async {
      final f = await start(tester, seed: marketSuggestion);
      await tester.tap(find.text('Dismiss'));
      await tester.pumpAndSettle();
      expect(f.ai.decisions.single.approve, isFalse);
      expect(find.text('Dismissed. Nothing was changed.'), findsOneWidget);
      expect(find.text('Suggestion: Food'), findsNothing);
      await tester.tap(find.text('Dismissed'));
      await tester.pumpAndSettle();
      expect(
        find.text('You dismissed this. Nothing was changed.'),
        findsOneWidget,
      );
    });
  });

  group('a suggestion that no longer applies', () {
    testWidgets('can only be dismissed', (tester) async {
      await start(tester, seed: (f) => marketSuggestion(f, stale: true));
      expect(
        find.text(
          'This entry has changed since, so this suggestion no longer applies.',
        ),
        findsOneWidget,
      );
      expect(find.text('Put in Food'), findsNothing);
      expect(find.text('Choose another'), findsNothing);
      expect(find.text('Dismiss'), findsOneWidget);
    });
  });

  group('when things fail', () {
    testWidgets('the list can be retried', (tester) async {
      final f = LedgerFixture();
      f.ledger.addAccount('Bank', opening: 500000);
      f.ledger.categoryList = const [_food];
      marketSuggestion(f);
      f.ai.failList = true;
      await pumpApp(
        tester,
        auth: FakeAuthRepository(initialUser: _user),
        profile: _onboarded(),
        ledger: f,
      );
      await openTab(tester, 'Plan');
      await tester.tap(find.text('AI Manager'));
      await tester.pumpAndSettle();
      expect(find.text('Suggestions could not be loaded.'), findsOneWidget);
      f.ai.failList = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('Suggestion: Food'), findsOneWidget);
    });
  });

  testWidgets('during the deletion grace period nothing can be decided', (
    tester,
  ) async {
    await start(
      tester,
      seed: marketSuggestion,
      deletion: DateTime.now().add(const Duration(days: 20)),
    );
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Put in Food'),
          )
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Look for suggestions'),
          )
          .onPressed,
      isNull,
    );
  });
}
