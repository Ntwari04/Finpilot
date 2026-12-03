import 'package:finpilot/features/accounts/presentation/account_detail_screen.dart';
import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/profile/domain/profile_repository.dart';
import 'package:finpilot/features/reports/domain/report.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';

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

final _now = DateTime.now();
final _thisMonth = DateTime(_now.year, _now.month);
final _lastMonth = DateTime(_now.year, _now.month - 1);

/// This month: Food 46,000 (30,000 + 20,000 less a 4,000 refund), Transport 15,000, uncategorised 5,000, income 200,000.
void _seedMonth(LedgerFixture f) {
  final r = f.reports;
  r.add(
    _thisMonth,
    kind: ReportKind.income,
    amount: 200000,
    categoryId: 'cat-salary',
    categoryName: 'Salary',
    description: 'Monthly pay',
    type: 'income',
  );
  r.add(
    _thisMonth,
    kind: ReportKind.spending,
    amount: 30000,
    categoryId: 'cat-food',
    categoryName: 'Food',
    description: 'Market',
    day: 3,
  );
  r.add(
    _thisMonth,
    kind: ReportKind.spending,
    amount: 20000,
    categoryId: 'cat-food',
    categoryName: 'Food',
    description: 'Supermarket',
    day: 5,
  );
  r.add(
    _thisMonth,
    kind: ReportKind.spending,
    amount: -4000,
    categoryId: 'cat-food',
    categoryName: 'Food',
    description: 'Returned item',
    type: 'refund',
    day: 7,
  );
  r.add(
    _thisMonth,
    kind: ReportKind.spending,
    amount: 15000,
    categoryId: 'cat-transport',
    categoryName: 'Transport',
    description: 'Bus pass',
    day: 2,
  );
  r.add(
    _thisMonth,
    kind: ReportKind.spending,
    amount: 5000,
    description: 'Something unlabelled',
    day: 9,
  );
}

void main() {
  late String accountId;

  Future<LedgerFixture> start(
    WidgetTester tester, {
    void Function(LedgerFixture f)? seed,
  }) async {
    final f = LedgerFixture();
    accountId = f.ledger.addAccount('Bank', opening: 500000);
    seed?.call(f);
    await pumpApp(
      tester,
      auth: FakeAuthRepository(initialUser: _user),
      profile: _onboarded(),
      ledger: f,
    );
    return f;
  }

  Future<void> openReports(WidgetTester tester) async {
    await openTab(tester, 'Plan');
    await tester.tap(find.text('Reports'));
    await tester.pumpAndSettle();
  }

  group('opening reports', () {
    testWidgets('from the Plan tab', (tester) async {
      await start(tester, seed: _seedMonth);
      await openReports(tester);
      expect(find.text('Where the money went'), findsOneWidget);
    });

    testWidgets('from "See where it went" on the Overview', (tester) async {
      await start(tester, seed: _seedMonth);
      await tester.dragUntilVisible(
        find.text('See where it went'),
        find.byType(Scrollable).first,
        const Offset(0, -200),
      );
      await tester.tap(find.text('See where it went'));
      await tester.pumpAndSettle();
      expect(find.text('Where the money went'), findsOneWidget);
    });
  });

  group('the month', () {
    testWidgets('shows income, spending and the difference', (tester) async {
      await start(tester, seed: _seedMonth);
      await openReports(tester);
      expect(find.text('Income received'), findsOneWidget);
      expect(find.text('RWF 200,000'), findsWidgets);
      expect(find.text('RWF 66,000'), findsWidgets);
      expect(find.text('Received less spent'), findsOneWidget);
      expect(find.text('RWF 134,000'), findsOneWidget);
    });

    testWidgets('says plainly when more was spent than received', (
      tester,
    ) async {
      await start(
        tester,
        seed: (f) {
          f.reports.add(
            _thisMonth,
            kind: ReportKind.income,
            amount: 10000,
            categoryId: 'cat-salary',
            categoryName: 'Salary',
            type: 'income',
          );
          f.reports.add(
            _thisMonth,
            kind: ReportKind.spending,
            amount: 25000,
            categoryId: 'cat-food',
            categoryName: 'Food',
          );
        },
      );
      await openReports(tester);
      expect(find.text('Spent more than received'), findsOneWidget);
      expect(find.text('RWF 15,000'), findsOneWidget);
    });

    testWidgets('lists spending largest first, with share and entries', (
      tester,
    ) async {
      await start(tester, seed: _seedMonth);
      await openReports(tester);
      final food = tester.getTopLeft(find.text('Food')).dy;
      final transport = tester.getTopLeft(find.text('Transport')).dy;
      final none = tester.getTopLeft(find.text('Uncategorised')).dy;
      expect(food, lessThan(transport));
      expect(transport, lessThan(none));
      expect(find.text('RWF 46,000'), findsOneWidget);
      expect(find.text('70% of the total, 3 entries'), findsOneWidget);
      expect(find.text('23% of the total, 1 entry'), findsOneWidget);
      expect(find.text('8% of the total, 1 entry'), findsOneWidget);
    });

    testWidgets('lists where income came from', (tester) async {
      await start(tester, seed: _seedMonth);
      await openReports(tester);
      expect(find.text('Where it came from'), findsOneWidget);
      expect(find.text('Salary'), findsOneWidget);
      expect(find.text('100% of the total, 1 entry'), findsOneWidget);
    });

    testWidgets('a month with nothing in it says so', (tester) async {
      await start(tester);
      await openReports(tester);
      expect(find.text('Nothing was recorded this month.'), findsOneWidget);
      expect(find.text('Where the money went'), findsNothing);
      expect(find.textContaining('the month before'), findsNothing);
    });

    testWidgets('compares with the month before, in words', (tester) async {
      await start(
        tester,
        seed: (f) {
          f.reports.add(
            _thisMonth,
            kind: ReportKind.spending,
            amount: 70000,
            categoryId: 'cat-food',
            categoryName: 'Food',
          );
          f.reports.add(
            _lastMonth,
            kind: ReportKind.spending,
            amount: 50000,
            categoryId: 'cat-food',
            categoryName: 'Food',
          );
        },
      );
      await openReports(tester);
      expect(
        find.text('You spent RWF 20,000 more than the month before.'),
        findsOneWidget,
      );
    });

    testWidgets('and says less, or the same', (tester) async {
      final f = await start(
        tester,
        seed: (f) {
          f.reports.add(
            _thisMonth,
            kind: ReportKind.spending,
            amount: 30000,
            categoryId: 'cat-food',
            categoryName: 'Food',
          );
          f.reports.add(
            _lastMonth,
            kind: ReportKind.spending,
            amount: 50000,
            categoryId: 'cat-food',
            categoryName: 'Food',
          );
        },
      );
      await openReports(tester);
      expect(
        find.text('You spent RWF 20,000 less than the month before.'),
        findsOneWidget,
      );
      expect(f.reports.monthCalls, isNotEmpty);
    });

    testWidgets('equal spending is the same as the month before', (
      tester,
    ) async {
      await start(
        tester,
        seed: (f) {
          for (final m in [_thisMonth, _lastMonth]) {
            f.reports.add(
              m,
              kind: ReportKind.spending,
              amount: 30000,
              categoryId: 'cat-food',
              categoryName: 'Food',
            );
          }
        },
      );
      await openReports(tester);
      expect(
        find.text('You spent the same as the month before.'),
        findsOneWidget,
      );
    });

    testWidgets('the arrows move between months', (tester) async {
      final f = await start(
        tester,
        seed: (f) {
          _seedMonth(f);
          f.reports.add(
            _lastMonth,
            kind: ReportKind.spending,
            amount: 12000,
            categoryId: 'cat-rent',
            categoryName: 'Rent',
          );
        },
      );
      await openReports(tester);
      expect(find.text(DateFormat.yMMMM().format(_thisMonth)), findsOneWidget);
      await tester.tap(find.byTooltip('Previous month'));
      await tester.pumpAndSettle();
      expect(find.text(DateFormat.yMMMM().format(_lastMonth)), findsOneWidget);
      expect(find.text('Rent'), findsOneWidget);
      expect(find.text('Food'), findsNothing);
      expect(f.reports.monthCalls.last, _lastMonth);
      await tester.tap(find.byTooltip('Next month'));
      await tester.pumpAndSettle();
      expect(find.text('Food'), findsOneWidget);
    });
  });

  group('drilling down', () {
    testWidgets('a spending line opens the entries behind it', (tester) async {
      await start(tester, seed: _seedMonth);
      await openReports(tester);
      await tester.tap(find.text('Food'));
      await tester.pumpAndSettle();
      expect(
        find.text('${DateFormat.yMMMM().format(_thisMonth)}: RWF 46,000'),
        findsOneWidget,
      );
      expect(find.text('3 entries'), findsOneWidget);
      expect(find.text('Market'), findsOneWidget);
      expect(find.text('Supermarket'), findsOneWidget);
      expect(find.text('Returned item'), findsOneWidget);
      expect(find.text('RWF 30,000'), findsOneWidget);
      expect(find.text('RWF 20,000'), findsOneWidget);
    });

    testWidgets('a refund shows as money taken off', (tester) async {
      await start(tester, seed: _seedMonth);
      await openReports(tester);
      await tester.tap(find.text('Food'));
      await tester.pumpAndSettle();
      expect(find.text('-RWF 4,000'), findsOneWidget);
      expect(find.textContaining('Refund'), findsOneWidget);
    });

    testWidgets('the uncategorised line opens its entries', (tester) async {
      final f = await start(tester, seed: _seedMonth);
      await openReports(tester);
      await tester.tap(find.text('Uncategorised'));
      await tester.pumpAndSettle();
      expect(find.text('Something unlabelled'), findsOneWidget);
      expect(f.reports.entryCalls.last.categoryId, isNull);
      expect(f.reports.entryCalls.last.kind, ReportKind.spending);
    });

    testWidgets('an income line opens income entries', (tester) async {
      final f = await start(tester, seed: _seedMonth);
      await openReports(tester);
      await tester.tap(find.text('Salary'));
      await tester.pumpAndSettle();
      expect(find.text('Monthly pay'), findsOneWidget);
      expect(f.reports.entryCalls.last.kind, ReportKind.income);
      expect(f.reports.entryCalls.last.categoryId, 'cat-salary');
    });

    testWidgets('drilling into a past month asks for that month', (
      tester,
    ) async {
      final f = await start(
        tester,
        seed: (f) => f.reports.add(
          _lastMonth,
          kind: ReportKind.spending,
          amount: 12000,
          categoryId: 'cat-rent',
          categoryName: 'Rent',
          description: 'Landlord',
        ),
      );
      await openReports(tester);
      await tester.tap(find.byTooltip('Previous month'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rent'));
      await tester.pumpAndSettle();
      expect(find.text('Landlord'), findsOneWidget);
      expect(f.reports.entryCalls.last.month, _lastMonth);
    });

    testWidgets('an entry opens its account', (tester) async {
      await start(tester, seed: _seedMonth);
      await openReports(tester);
      await tester.tap(find.text('Transport'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Bus pass'));
      await tester.pumpAndSettle();
      expect(find.byType(AccountDetailScreen), findsOneWidget);
      expect(accountId, isNotEmpty);
    });

    testWidgets('says when only some of the entries are shown', (tester) async {
      await start(
        tester,
        seed: (f) {
          for (var i = 0; i < 205; i++) {
            f.reports.add(
              _thisMonth,
              kind: ReportKind.spending,
              amount: 100,
              categoryId: 'cat-food',
              categoryName: 'Food',
              description: 'Item $i',
            );
          }
        },
      );
      await openReports(tester);
      await tester.tap(find.text('Food'));
      await tester.pumpAndSettle();
      expect(find.text('205 entries'), findsOneWidget);
      await tester.dragUntilVisible(
        find.text('Showing the latest 200 of 205 entries.'),
        find.byType(Scrollable).first,
        const Offset(0, -400),
      );
      expect(
        find.text('Showing the latest 200 of 205 entries.'),
        findsOneWidget,
      );
    });
  });

  group('the last six months', () {
    testWidgets('shows income and spending for each month', (tester) async {
      await start(tester, seed: _seedMonth);
      await openReports(tester);
      await tester.dragUntilVisible(
        find.text('Last 6 months'),
        find.byType(Scrollable).first,
        const Offset(0, -300),
      );
      expect(find.text('Last 6 months'), findsOneWidget);
      expect(find.text(DateFormat.yMMM().format(_thisMonth)), findsOneWidget);
      expect(
        find.text(
          DateFormat.yMMM().format(DateTime(_now.year, _now.month - 5)),
        ),
        findsOneWidget,
      );
    });
  });

  group('when things fail', () {
    testWidgets('the month can be retried', (tester) async {
      final f = await start(tester, seed: _seedMonth);
      f.reports.failMonth = true;
      await openReports(tester);
      expect(find.text('This report could not be loaded.'), findsOneWidget);
      f.reports.failMonth = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('Where the money went'), findsOneWidget);
    });

    testWidgets('a failing trend does not hide the report', (tester) async {
      final f = await start(tester, seed: _seedMonth);
      f.reports.failTrend = true;
      await openReports(tester);
      expect(find.text('Where the money went'), findsOneWidget);
      await tester.dragUntilVisible(
        find.text('The trend could not be loaded.'),
        find.byType(Scrollable).first,
        const Offset(0, -300),
      );
      expect(find.text('The trend could not be loaded.'), findsOneWidget);
      f.reports.failTrend = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('The trend could not be loaded.'), findsNothing);
    });

    testWidgets('the entries can be retried', (tester) async {
      final f = await start(tester, seed: _seedMonth);
      await openReports(tester);
      f.reports.failEntries = true;
      await tester.tap(find.text('Food'));
      await tester.pumpAndSettle();
      expect(find.text('These entries could not be loaded.'), findsOneWidget);
      f.reports.failEntries = false;
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('Market'), findsOneWidget);
    });
  });
}
