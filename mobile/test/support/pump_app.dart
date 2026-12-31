import 'package:finpilot/app/app.dart';
import 'package:finpilot/features/accounts/presentation/accounts_providers.dart';
import 'package:finpilot/features/ai/presentation/ai_providers.dart';
import 'package:finpilot/features/detections/presentation/detections_providers.dart';
import 'package:finpilot/features/auth/presentation/auth_providers.dart';
import 'package:finpilot/features/bills/presentation/bills_providers.dart';
import 'package:finpilot/features/budgets/presentation/budget_providers.dart';
import 'package:finpilot/features/debts/presentation/debts_providers.dart';
import 'package:finpilot/features/goals/presentation/goals_providers.dart';
import 'package:finpilot/features/notifications/presentation/notifications_providers.dart';
import 'package:finpilot/features/imports/presentation/import_providers.dart';
import 'package:finpilot/features/onboarding/presentation/intro_providers.dart';
import 'package:finpilot/features/outbox/presentation/outbox_providers.dart';
import 'package:finpilot/features/profile/presentation/profile_providers.dart';
import 'package:finpilot/features/push/presentation/push_providers.dart';
import 'package:finpilot/features/reconciliation/presentation/reconciliation_providers.dart';
import 'package:finpilot/features/reports/presentation/reports_providers.dart';
import 'package:finpilot/features/transactions/presentation/transactions_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_ledger.dart';
import 'fakes.dart';

/// Pumps the whole app (real router, real screens) against in-memory repositories.
Future<void> pumpApp(
  WidgetTester tester, {
  required FakeAuthRepository auth,
  required FakeProfileRepository profile,
  LedgerFixture? ledger,
  Size size = const Size(800, 1600),
  bool introSeen = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final fixture = ledger ?? LedgerFixture();
  await tester.pumpWidget(
    ProviderScope(
      retry: (retryCount, error) => null,
      overrides: [
        introSeenAtStartProvider.overrideWithValue(introSeen),
        authRepositoryProvider.overrideWithValue(auth),
        profileRepositoryProvider.overrideWithValue(profile),
        accountsRepositoryProvider.overrideWithValue(fixture.accounts),
        transactionsRepositoryProvider.overrideWithValue(fixture.transactions),
        reconciliationRepositoryProvider.overrideWithValue(
          fixture.reconciliation,
        ),
        importRepositoryProvider.overrideWithValue(fixture.imports),
        budgetRepositoryProvider.overrideWithValue(fixture.budgets),
        recurringRepositoryProvider.overrideWithValue(fixture.recurring),
        goalsRepositoryProvider.overrideWithValue(fixture.goals),
        debtsRepositoryProvider.overrideWithValue(fixture.debts),
        reportsRepositoryProvider.overrideWithValue(fixture.reports),
        aiRepositoryProvider.overrideWithValue(fixture.ai),
        detectionsRepositoryProvider.overrideWithValue(fixture.detections),
        notificationsRepositoryProvider.overrideWithValue(
          fixture.notifications,
        ),
        pushServiceProvider.overrideWithValue(fixture.pushService),
        pushRepositoryProvider.overrideWithValue(fixture.pushRepository),
        pushChoiceStoreProvider.overrideWithValue(fixture.pushStore),
        csvFilePickerProvider.overrideWithValue(fixture.picker),
        outboxStoreProvider.overrideWithValue(fixture.outboxStore),
        connectivityMonitorProvider.overrideWithValue(fixture.connectivity),
        // Tests drive retries themselves; no timers or connection listeners running in the background.
        outboxAutoSyncProvider.overrideWithValue(false),
      ],
      child: const FinPilotApp(),
    ),
  );
  await tester.pumpAndSettle();
}

Finder field(String label) => find.widgetWithText(TextFormField, label);

/// Taps a bottom-navigation tab (not the same label elsewhere on screen).
Future<void> openTab(WidgetTester tester, String label) async {
  await tester.tap(
    find.descendant(of: find.byType(NavigationBar), matching: find.text(label)),
  );
  await tester.pumpAndSettle();
}
