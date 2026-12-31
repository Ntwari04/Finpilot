import 'dart:io';

import 'package:finpilot/app/router.dart';
import 'package:finpilot/app/router_redirect.dart';
import 'package:finpilot/features/accounts/domain/account.dart';
import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/bills/domain/recurring.dart';
import 'package:finpilot/features/profile/domain/profile_repository.dart';
import 'package:finpilot/features/transactions/domain/ledger.dart';
import 'package:finpilot/shared/money/money.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_ledger.dart';
import '../support/fakes.dart';
import '../support/pump_app.dart';

/// Every screen at iPhone sizes, with the status bar or Dynamic Island and the home indicator. A layout overflow
/// fails the test by itself; on top of that nothing may sit under the top inset, or under the bottom inset once
/// scrolled to the end.
class _Phone {
  const _Phone(this.name, this.size, this.top, this.bottom);

  final String name;
  final Size size;
  final double top;
  final double bottom;
}

const _phones = [
  _Phone('iPhone SE', Size(375, 667), 20, 0),
  _Phone('iPhone 16', Size(393, 852), 59, 34),
  _Phone('iPhone 16 Pro Max', Size(440, 956), 62, 34),
];

class _Seed {
  _Seed() {
    account = fixture.ledger.addAccount(
      'Bank of Kigali salary account',
      opening: 125000000,
    );
    fixture.ledger.addAccount('MoMo', type: AccountType.mobileMoney);
    fixture.ledger.seedEntry(
      account,
      TransactionType.expense,
      48500,
      DateTime(2026, 12, 20),
      description: 'Groceries at the Kimironko market for the whole week',
    );
  }

  final fixture = LedgerFixture();
  late final String account;
  late final String goal;
  late final String debt;
  late final String bill;

  Future<void> addPlans() async {
    goal = await fixture.goals.create(
      name: 'School fees for next September',
      target: const Money(2400000),
      targetDate: DateTime(2027, 9, 1),
    );
    debt = await fixture.debts.create(
      name: 'Motorbike loan',
      creditor: 'Umwalimu SACCO',
      startingBalance: const Money(900000),
      minimumPayment: const Money(75000),
      dueDay: 5,
    );
    bill = await fixture.recurring.create(
      kind: RecurringKind.bill,
      name: 'Rent for the apartment in Kacyiru',
      amount: const Money(350000),
      frequency: RecurringFrequency.monthly,
      startDate: DateTime(2027, 1, 1),
      accountId: account,
    );
  }

  List<String> get routes => [
    Routes.home,
    Routes.settings,
    Routes.outbox,
    Routes.accountNew,
    Routes.accountDetail(account),
    '/accounts/$account/import',
    '/accounts/$account/imports',
    '/accounts/$account/reconcile',
    '/accounts/$account/reconciliations',
    Routes.transactionNewPath,
    Routes.transferNewPath,
    Routes.bills,
    Routes.billNew,
    Routes.billEdit(bill),
    Routes.goals,
    Routes.goalNew,
    Routes.goal(goal),
    Routes.goalEdit(goal),
    Routes.debts,
    Routes.debtNew,
    Routes.debt(debt),
    '/debts/$debt/edit',
    Routes.notifications,
    Routes.notificationSettings,
    Routes.reports,
    Routes.aiManager,
    Routes.weeklyReview,
    Routes.detected,
  ];
}

void _useIPhone(WidgetTester tester, _Phone phone, double textScale) {
  final insets = FakeViewPadding(top: phone.top, bottom: phone.bottom);
  tester.view.padding = insets;
  tester.view.viewPadding = insets;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

Iterable<Rect> _visibleText(WidgetTester tester) => find
    .byType(RichText)
    .hitTestable()
    .evaluate()
    .map((e) => tester.getRect(find.byElementPredicate((x) => x == e)));

Future<void> _scrollToEnd(WidgetTester tester) async {
  // Lazy lists learn their length as they go, so ask more than once.
  for (var i = 0; i < 4; i++) {
    for (final state in tester.stateList<ScrollableState>(
      find.byType(Scrollable),
    )) {
      if (state.axisDirection == AxisDirection.down) {
        state.position.jumpTo(state.position.maxScrollExtent);
      }
    }
    await tester.pumpAndSettle();
  }
}

void _expectInsideSafeArea(
  WidgetTester tester,
  _Phone phone,
  String where, {
  bool bottom = false,
}) {
  for (final rect in _visibleText(tester)) {
    if (bottom) {
      expect(
        rect.bottom,
        lessThanOrEqualTo(phone.size.height - phone.bottom + 0.5),
        reason: '$where: text under the home indicator',
      );
    } else {
      expect(
        rect.top,
        greaterThanOrEqualTo(phone.top - 0.5),
        reason: '$where: text under the status bar',
      );
    }
  }
}

Future<void> _pump(
  WidgetTester tester,
  _Phone phone, {
  required _Seed seed,
  bool signedIn = true,
  bool onboarded = true,
  bool introSeen = true,
}) => pumpApp(
  tester,
  size: phone.size,
  introSeen: introSeen,
  auth: FakeAuthRepository(
    initialUser: signedIn
        ? const AuthUser(id: 'user-1', email: 'aline@example.test')
        : null,
  ),
  profile: FakeProfileRepository(
    profile: Profile(
      id: 'user-1',
      fullName: 'Aline Uwase',
      onboardingCompleted: onboarded,
    ),
  ),
  ledger: seed.fixture,
);

void main() {
  setUpAll(() async {
    // The real font, so that line lengths are what a phone would show.
    final loader = FontLoader('Outfit');
    for (final weight in ['Regular', 'Bold']) {
      loader.addFont(
        File(
          'assets/fonts/Outfit-$weight.ttf',
        ).readAsBytes().then((b) => ByteData.sublistView(b)),
      );
    }
    await loader.load();
  });

  for (final phone in _phones) {
    for (final scale in [1.0, 1.4]) {
      group('${phone.name}, text x$scale', () {
        testWidgets('signed-in screens fit', (tester) async {
          final seed = _Seed();
          await seed.addPlans();
          _useIPhone(tester, phone, scale);
          await _pump(tester, phone, seed: seed);
          final router = ProviderScope.containerOf(
            tester.element(find.byType(NavigationBar)),
          ).read(routerProvider);

          for (final route in seed.routes) {
            router.go(route);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull, reason: route);
            _expectInsideSafeArea(tester, phone, route);
            await _scrollToEnd(tester);
            expect(tester.takeException(), isNull, reason: route);
            _expectInsideSafeArea(tester, phone, route, bottom: true);
          }

          router.go(Routes.home);
          await tester.pumpAndSettle();
          for (final tab in ['Overview', 'Accounts', 'Activity', 'Plan']) {
            await openTab(tester, tab);
            expect(tester.takeException(), isNull, reason: tab);
            _expectInsideSafeArea(tester, phone, tab);
          }
        });

        testWidgets('signed-out and first-run screens fit', (tester) async {
          _useIPhone(tester, phone, scale);
          await _pump(tester, phone, seed: _Seed(), signedIn: false);
          final router = ProviderScope.containerOf(
            tester.element(find.byType(Scaffold).first),
          ).read(routerProvider);

          for (final route in [
            Routes.login,
            Routes.register,
            Routes.forgotPassword,
          ]) {
            router.go(route);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull, reason: route);
            _expectInsideSafeArea(tester, phone, route);
          }
        });

        testWidgets('introduction fits, to its last slide', (tester) async {
          _useIPhone(tester, phone, scale);
          await _pump(
            tester,
            phone,
            seed: _Seed(),
            signedIn: false,
            introSeen: false,
          );
          _expectInsideSafeArea(tester, phone, 'introduction');

          await tester.tap(find.text('Skip'));
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          await _scrollToEnd(tester);
          _expectInsideSafeArea(tester, phone, 'introduction', bottom: true);
        });

        testWidgets('onboarding fits', (tester) async {
          _useIPhone(tester, phone, scale);
          await _pump(tester, phone, seed: _Seed(), onboarded: false);

          expect(tester.takeException(), isNull);
          _expectInsideSafeArea(tester, phone, 'onboarding');
          await _scrollToEnd(tester);
          _expectInsideSafeArea(tester, phone, 'onboarding', bottom: true);
        });

        testWidgets('forms still fit with the keyboard up', (tester) async {
          final seed = _Seed();
          await seed.addPlans();
          _useIPhone(tester, phone, scale);
          await _pump(tester, phone, seed: seed);
          final router = ProviderScope.containerOf(
            tester.element(find.byType(NavigationBar)),
          ).read(routerProvider);
          tester.view.viewInsets = const FakeViewPadding(bottom: 336);

          for (final route in [
            Routes.accountNew,
            Routes.transactionNewPath,
            Routes.transferNewPath,
            Routes.billNew,
            Routes.goalNew,
            Routes.debtNew,
            '/accounts/${seed.account}/reconcile',
          ]) {
            router.go(route);
            await tester.pumpAndSettle();
            await _scrollToEnd(tester);
            expect(tester.takeException(), isNull, reason: route);
          }
        });
      });
    }
  }
}
