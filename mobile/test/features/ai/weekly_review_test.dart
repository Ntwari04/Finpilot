import 'package:finpilot/features/ai/domain/weekly_review.dart';
import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/profile/domain/profile_repository.dart';
import 'package:finpilot/shared/money/money.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fake_ledger.dart';
import '../../support/fakes.dart';
import '../../support/pump_app.dart';

const _user = AuthUser(id: 'user-1', email: 'aline@example.rw');

FakeProfileRepository _onboarded() => FakeProfileRepository(
  profile: const Profile(
    id: 'user-1',
    fullName: 'Aline Uwase',
    onboardingCompleted: true,
  ),
);

Finding _f(
  String kind,
  FindingLabel label,
  String text, {
  int count = 3,
  String evidence = 'entries',
  int? amount,
}) => Finding(
  kind: kind,
  label: label,
  text: text,
  amount: amount == null ? null : Money(amount),
  evidence: Evidence(kind: evidence, count: count),
);

final _spending = _f(
  'spending',
  FindingLabel.actual,
  'You spent RWF 85,000 this week. That is RWF 35,000 more than the week before (RWF 50,000).',
  count: 6,
  amount: 85000,
);
final _top = _f(
  'top_categories',
  FindingLabel.actual,
  'Most of your spending went to Food (RWF 65,000), Transport (RWF 15,000).',
);
final _dup = _f(
  'possible_duplicates',
  FindingLabel.check,
  '1 expense might have been entered twice: "Market" RWF 30,000. Check whether both are real.',
  count: 2,
);
final _bills = _f(
  'upcoming_bills',
  FindingLabel.forecast,
  'Bills due in the next 7 days: Rent RWF 80,000 (Fri 5 Dec).',
  count: 1,
  evidence: 'occurrences',
);
final _uncat = _f(
  'uncategorised',
  FindingLabel.actual,
  '1 entry (RWF 5,000) this week has no category. The AI Manager can suggest categories.',
  count: 1,
);
final _thin = _f(
  'thin_week',
  FindingLabel.uncertain,
  'Only 2 entries were recorded this week, so this review may not show everything you spent or received.',
  count: 2,
);
final _noData = _f(
  'no_data',
  FindingLabel.uncertain,
  'Nothing has been recorded yet, so there is nothing to review.',
  count: 0,
  evidence: 'none',
);

void main() {
  Future<LedgerFixture> start(
    WidgetTester tester,
    List<Finding> findings,
  ) async {
    final f = LedgerFixture();
    f.ledger.addAccount('Bank', opening: 500000);
    f.ai.reviewFindings = findings;
    await pumpApp(
      tester,
      auth: FakeAuthRepository(initialUser: _user),
      profile: _onboarded(),
      ledger: f,
    );
    await openTab(tester, 'Plan');
    await tester.tap(find.text('AI Manager'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Weekly review'));
    await tester.pumpAndSettle();
    return f;
  }

  testWidgets('shows what happened, with the records behind it', (
    tester,
  ) async {
    await start(tester, [_spending, _top]);
    expect(find.text('What happened'), findsOneWidget);
    expect(
      find.text(
        'You spent RWF 85,000 this week. That is RWF 35,000 more than the week before (RWF 50,000).',
      ),
      findsOneWidget,
    );
    expect(find.text('Based on 6 entries.'), findsOneWidget);
    expect(find.text('Based on 3 entries.'), findsOneWidget);
    expect(find.text('Recorded'), findsNWidgets(2));
  });

  testWidgets('keeps recorded, checking and forecast apart, in that order', (
    tester,
  ) async {
    await start(tester, [_bills, _dup, _spending]);
    expect(find.text('What happened'), findsOneWidget);
    expect(find.text('Worth checking'), findsOneWidget);
    expect(find.text('Coming up'), findsOneWidget);
    final happened = tester.getTopLeft(find.text('What happened')).dy;
    final check = tester.getTopLeft(find.text('Worth checking')).dy;
    final ahead = tester.getTopLeft(find.text('Coming up')).dy;
    expect(happened, lessThan(check));
    expect(check, lessThan(ahead));
    expect(find.text('Forecast'), findsOneWidget);
    expect(find.text('Check'), findsOneWidget);
    expect(find.text('Based on 1 scheduled item.'), findsOneWidget);
    expect(
      find.textContaining('A forecast is what is scheduled'),
      findsOneWidget,
    );
  });

  testWidgets('limits of the data come first, and claim no records', (
    tester,
  ) async {
    await start(tester, [_spending, _thin]);
    expect(find.text('Limits of this review'), findsOneWidget);
    expect(find.text('Limited data'), findsOneWidget);
    final limits = tester.getTopLeft(find.text('Limits of this review')).dy;
    final happened = tester.getTopLeft(find.text('What happened')).dy;
    expect(limits, lessThan(happened));
  });

  testWidgets('an account with nothing recorded says so, and nothing else', (
    tester,
  ) async {
    await start(tester, [_noData]);
    expect(
      find.text(
        'Nothing has been recorded yet, so there is nothing to review.',
      ),
      findsOneWidget,
    );
    expect(find.text('What happened'), findsNothing);
    expect(find.textContaining('Based on'), findsNothing);
  });

  testWidgets('starts on the latest finished week and cannot go later', (
    tester,
  ) async {
    final f = await start(tester, [_spending]);
    expect(f.ai.reviewCalls.first, isNull);
    final later = tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, Icons.chevron_right),
    );
    expect(later.onPressed, isNull);
  });

  testWidgets('the arrows move between weeks', (tester) async {
    final f = await start(tester, [_spending]);
    await tester.tap(find.byTooltip('Earlier week'));
    await tester.pumpAndSettle();
    final asked = f.ai.reviewCalls.last!;
    expect(asked.weekday, DateTime.monday);
    final later = tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, Icons.chevron_right),
    );
    expect(later.onPressed, isNotNull);
    await tester.tap(find.byTooltip('Later week'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<IconButton>(
            find.widgetWithIcon(IconButton, Icons.chevron_right),
          )
          .onPressed,
      isNull,
    );
  });

  testWidgets('"no category" leads to the suggestions', (tester) async {
    await start(tester, [_uncat]);
    await tester.tap(find.text('Review suggestions'));
    await tester.pumpAndSettle();
    expect(find.text('Suggestions only'), findsOneWidget);
  });

  testWidgets('bills lead to the bills', (tester) async {
    await start(tester, [_bills]);
    await tester.tap(find.text('Open bills'));
    await tester.pumpAndSettle();
    expect(find.text('Bills and regular income'), findsOneWidget);
  });

  testWidgets('a failure can be retried', (tester) async {
    final f = LedgerFixture();
    f.ledger.addAccount('Bank', opening: 500000);
    f.ai.reviewFindings = [_spending];
    f.ai.failReview = true;
    await pumpApp(
      tester,
      auth: FakeAuthRepository(initialUser: _user),
      profile: _onboarded(),
      ledger: f,
    );
    await openTab(tester, 'Plan');
    await tester.tap(find.text('AI Manager'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Weekly review'));
    await tester.pumpAndSettle();
    expect(find.text('The review could not be loaded.'), findsOneWidget);
    f.ai.failReview = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('What happened'), findsOneWidget);
  });
}
