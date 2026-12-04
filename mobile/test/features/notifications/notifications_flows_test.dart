import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/notifications/domain/app_notification.dart';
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

DateTime _day(int offset) {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day + offset);
}

Future<LedgerFixture> _start(
  WidgetTester tester, {
  void Function(LedgerFixture f)? seed,
  FakeProfileRepository? profile,
  bool openInbox = true,
}) async {
  final f = LedgerFixture();
  f.ledger.addAccount('Bank', opening: 500000);
  seed?.call(f);
  await pumpApp(
    tester,
    auth: FakeAuthRepository(initialUser: _user),
    profile: profile ?? _onboarded(),
    ledger: f,
  );
  if (openInbox) {
    await tester.tap(find.byTooltip(RegExp(r'^Reminders')));
    await tester.pumpAndSettle();
  }
  return f;
}

void main() {
  testWidgets('with no reminders the inbox says what will appear', (
    tester,
  ) async {
    await _start(tester);
    expect(find.textContaining('No reminders yet'), findsOneWidget);
    expect(find.text('Mark all as read'), findsNothing);
  });

  testWidgets('the bell says how many reminders are unread', (tester) async {
    await _start(
      tester,
      openInbox: false,
      seed: (f) {
        f.notifications.add(title: 'Rent is due in 2 days');
        f.notifications.add(title: 'Old news', read: true);
        f.notifications.add(title: 'Phone target date is tomorrow');
      },
    );
    expect(find.byTooltip('Reminders, 2 unread'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
  });

  testWidgets('with nothing unread the bell has no number', (tester) async {
    await _start(
      tester,
      openInbox: false,
      seed: (f) => f.notifications.add(title: 'Old news', read: true),
    );
    expect(find.byTooltip('Reminders'), findsOneWidget);
  });

  testWidgets('reminders that have become due appear when the app opens', (
    tester,
  ) async {
    final f = await _start(
      tester,
      openInbox: false,
      seed: (f) => f.notifications.addWhenDue(title: 'Rent is due today'),
    );
    expect(find.byTooltip('Reminders, 1 unread'), findsOneWidget);
    await tester.tap(find.byTooltip('Reminders, 1 unread'));
    await tester.pumpAndSettle();
    expect(find.text('Rent is due today'), findsOneWidget);
    expect(f.notifications.generateCalls, greaterThan(0));
  });

  testWidgets('the inbox is shown even when creating new reminders fails', (
    tester,
  ) async {
    await _start(
      tester,
      seed: (f) {
        f.notifications.add(title: 'Rent is due in 2 days');
        f.notifications.failGenerate = true;
      },
    );
    expect(find.text('Rent is due in 2 days'), findsOneWidget);
  });

  testWidgets('a reminder shows its title, details and that it is unread', (
    tester,
  ) async {
    await _start(
      tester,
      seed: (f) => f.notifications.add(
        title: 'Rent is due in 2 days',
        body: 'RWF 80,000 to pay by 5 Jan 2027.',
      ),
    );
    expect(find.text('Rent is due in 2 days'), findsOneWidget);
    expect(find.textContaining('RWF 80,000 to pay by'), findsOneWidget);
    expect(find.textContaining('Unread'), findsOneWidget);
  });

  testWidgets('opening a bill reminder marks it read and shows the bills', (
    tester,
  ) async {
    final f = await _start(
      tester,
      seed: (f) => f.notifications.add(title: 'Rent is due in 2 days'),
    );
    await tester.tap(find.text('Rent is due in 2 days'));
    await tester.pumpAndSettle();
    expect(f.notifications.markReadCalls, hasLength(1));
    expect(find.text('Bills and regular income'), findsOneWidget);
  });

  testWidgets('opening a debt reminder shows that debt', (tester) async {
    final f = await _start(
      tester,
      seed: (f) {
        final id = f.debts.seed(name: 'Bank loan', balance: 300000);
        f.notifications.add(
          title: 'Payment on Bank loan is due in 2 days',
          kind: NotificationKind.debtDue,
          entityType: 'debt',
          entityId: id,
        );
      },
    );
    await tester.tap(find.text('Payment on Bank loan is due in 2 days'));
    await tester.pumpAndSettle();
    expect(find.text('Record payment'), findsOneWidget);
    expect(f.notifications.markReadCalls, hasLength(1));
  });

  testWidgets('opening a goal reminder shows that goal', (tester) async {
    await _start(
      tester,
      seed: (f) {
        final id = f.goals.seed(
          name: 'Phone',
          target: 300000,
          targetDate: _day(2),
        );
        f.notifications.add(
          title: 'Phone target date is in 2 days',
          kind: NotificationKind.goalDue,
          entityType: 'savings_goal',
          entityId: id,
        );
      },
    );
    await tester.tap(find.text('Phone target date is in 2 days'));
    await tester.pumpAndSettle();
    expect(find.text('Set money aside'), findsOneWidget);
  });

  testWidgets('opening a budget reminder shows the reports', (tester) async {
    await _start(
      tester,
      seed: (f) => f.notifications.add(
        title: 'Food is over its plan',
        body: 'RWF 500 over the RWF 10,000 assigned this month.',
        kind: NotificationKind.budgetOver,
        entityType: 'budget_allocation',
        entityId: 'alloc-1',
      ),
    );
    await tester.tap(find.text('Food is over its plan'));
    await tester.pumpAndSettle();
    expect(find.text('Reports'), findsWidgets);
    expect(find.text('Food is over its plan'), findsNothing);
  });

  testWidgets('an expected-income reminder says it is a forecast', (
    tester,
  ) async {
    await _start(
      tester,
      seed: (f) => f.notifications.add(
        title: 'Salary is expected in 2 days',
        body:
            'Expected RWF 300,000 on 6 Dec 2026. This is a forecast, not money received.',
        kind: NotificationKind.incomeDue,
      ),
    );
    expect(find.textContaining('forecast, not money received'), findsOneWidget);
  });

  testWidgets('budget and income reminders can be switched off and are saved', (
    tester,
  ) async {
    final f = await _start(tester);
    await tester.tap(find.byTooltip('Reminder settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SwitchListTile, 'Budgets'));
    await tester.tap(find.widgetWithText(SwitchListTile, 'Expected income'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save settings'));
    await tester.pumpAndSettle();
    final saved = f.notifications.savedPreferences.single;
    expect(saved.budgetsEnabled, isFalse);
    expect(saved.incomeEnabled, isFalse);
    expect(saved.billsEnabled, isTrue);
  });

  testWidgets('mark all as read clears the unread count', (tester) async {
    final f = await _start(
      tester,
      seed: (f) {
        f.notifications.add(title: 'One');
        f.notifications.add(title: 'Two');
      },
    );
    await tester.tap(find.text('Mark all as read'));
    await tester.pumpAndSettle();
    expect(f.notifications.markAllCalls, 1);
    expect(find.text('Mark all as read'), findsNothing);
    expect(find.textContaining('Unread'), findsNothing);
  });

  testWidgets('a failed load can be retried', (tester) async {
    final f = await _start(
      tester,
      seed: (f) {
        f.notifications.add(title: 'Rent is due in 2 days');
        f.notifications.failInbox = true;
      },
      openInbox: false,
    );
    await tester.tap(find.byTooltip('Reminders'));
    await tester.pumpAndSettle();
    expect(find.text('Reminders could not be loaded.'), findsOneWidget);
    f.notifications.failInbox = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('Rent is due in 2 days'), findsOneWidget);
  });

  testWidgets(
    'during the deletion grace period reminders are readable but not changed',
    (tester) async {
      final f = await _start(
        tester,
        profile: _onboarded(deletion: _day(20)),
        seed: (f) => f.notifications.add(title: 'Rent is due in 2 days'),
      );
      expect(find.text('Rent is due in 2 days'), findsOneWidget);
      final markAll = tester.widget<TextButton>(
        find.widgetWithText(TextButton, 'Mark all as read'),
      );
      expect(markAll.onPressed, isNull);
      await tester.tap(find.text('Rent is due in 2 days'));
      await tester.pumpAndSettle();
      expect(f.notifications.markReadCalls, isEmpty);
    },
  );

  testWidgets('settings can be reached from the settings screen', (
    tester,
  ) async {
    await _start(tester, openInbox: false);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reminder settings'));
    await tester.pumpAndSettle();
    expect(find.text('Save settings'), findsOneWidget);
  });

  testWidgets('settings are saved: kinds, days ahead and quiet hours', (
    tester,
  ) async {
    final f = await _start(tester);
    await tester.tap(find.byTooltip('Reminder settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SwitchListTile, 'Debt payments'));
    await tester.tap(find.widgetWithText(SwitchListTile, 'Quiet hours'));
    await tester.pumpAndSettle();
    expect(find.text('From'), findsOneWidget);
    expect(find.text('21:00'), findsOneWidget);
    expect(find.text('07:00'), findsOneWidget);
    await tester.tap(find.text('3 days before'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('On the day').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save settings'));
    await tester.pumpAndSettle();
    final saved = f.notifications.savedPreferences.single;
    expect(saved.debtsEnabled, isFalse);
    expect(saved.billsEnabled, isTrue);
    expect(saved.leadDays, 0);
    expect(saved.quietHoursEnabled, isTrue);
    expect(find.text('Settings saved.'), findsOneWidget);
  });

  testWidgets('quiet hours cannot start and end together', (tester) async {
    final f = await _start(
      tester,
      seed: (f) async {
        await f.notifications.savePreferences(
          const NotificationPreferences(
            quietHoursEnabled: true,
            quietStart: '08:00',
            quietEnd: '08:00',
          ),
        );
        f.notifications.savedPreferences.clear();
      },
      openInbox: false,
    );
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reminder settings'));
    await tester.pumpAndSettle();
    expect(
      find.text('Quiet hours must start and end at different times.'),
      findsOneWidget,
    );
    final save = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Save settings'),
    );
    expect(save.onPressed, isNull);
    expect(f.notifications.savedPreferences, isEmpty);
  });

  testWidgets('settings cannot be changed during the deletion grace period', (
    tester,
  ) async {
    await _start(
      tester,
      profile: _onboarded(deletion: _day(20)),
      openInbox: false,
    );
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reminder settings'));
    await tester.pumpAndSettle();
    final save = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Save settings'),
    );
    expect(save.onPressed, isNull);
  });
}
