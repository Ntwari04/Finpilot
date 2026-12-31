import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../features/bills/presentation/bills_screen.dart';
import '../features/debts/presentation/debt_detail_screen.dart';
import '../features/notifications/presentation/notification_settings_screen.dart';
import '../features/notifications/presentation/notifications_screen.dart';
import '../features/debts/presentation/debt_form_screen.dart';
import '../features/debts/presentation/debts_screen.dart';
import '../features/goals/presentation/goal_detail_screen.dart';
import '../features/goals/presentation/goal_form_screen.dart';
import '../features/goals/presentation/goals_screen.dart';
import '../features/bills/presentation/schedule_form_screen.dart';
import '../features/accounts/presentation/account_detail_screen.dart';
import '../features/accounts/presentation/add_account_screen.dart';
import '../features/auth/presentation/auth_providers.dart';
import '../features/imports/presentation/import_history_screen.dart';
import '../features/imports/presentation/import_screen.dart';
import '../features/reconciliation/presentation/reconcile_screen.dart';
import '../features/reconciliation/presentation/reconciliation_history_screen.dart';
import '../features/auth/presentation/forgot_password_screen.dart';
import '../features/auth/presentation/login_screen.dart';
import '../features/auth/presentation/register_screen.dart';
import '../features/dashboard/presentation/home_screen.dart';
import '../features/onboarding/presentation/intro_providers.dart';
import '../features/onboarding/presentation/onboarding_screen.dart';
import '../features/onboarding/presentation/splash_screen.dart';
import '../features/onboarding/presentation/welcome_screen.dart';
import '../features/outbox/presentation/outbox_screen.dart';
import '../features/ai/presentation/ai_manager_screen.dart';
import '../features/detections/presentation/detections_screen.dart';
import '../features/detections/presentation/message_capture_screen.dart';
import '../features/ai/presentation/weekly_review_screen.dart';
import '../features/profile/presentation/profile_providers.dart';
import '../features/reports/domain/report.dart';
import '../features/reports/presentation/report_entries_screen.dart';
import '../features/reports/presentation/reports_screen.dart';
import '../features/settings/presentation/settings_screen.dart';
import '../features/transactions/presentation/add_transaction_screen.dart';
import '../features/transactions/presentation/transfer_screen.dart';
import 'router_redirect.dart';

final routerProvider = Provider<GoRouter>((ref) {
  // GoRouter re-evaluates `redirect` whenever this notifier fires.
  final refresh = ValueNotifier<int>(0);
  ref.listen(authUserProvider, (_, next) {
    // Someone who has been signed in on this phone does not need the introduction after signing out.
    if (next.asData?.value != null) {
      ref.read(introSeenProvider.notifier).markSeen();
    }
    refresh.value++;
  }, fireImmediately: true);
  ref.listen(profileProvider, (_, _) => refresh.value++);

  SessionStatus session() {
    final auth = ref.read(authUserProvider);
    if (auth.hasError) return SessionStatus.signedOut;
    if (!auth.hasValue) return SessionStatus.loading;
    return auth.requireValue == null
        ? SessionStatus.signedOut
        : SessionStatus.signedIn;
  }

  bool? onboardingCompleted() {
    final profile = ref.read(profileProvider);
    return profile.hasValue ? profile.requireValue?.onboardingCompleted : null;
  }

  final router = GoRouter(
    initialLocation: Routes.splash,
    refreshListenable: refresh,
    redirect: (context, state) => computeRedirect(
      session: session(),
      onboardingCompleted: onboardingCompleted(),
      location: state.matchedLocation,
      introSeen: ref.read(introSeenProvider),
    ),
    routes: [
      GoRoute(path: Routes.splash, builder: (_, _) => const SplashScreen()),
      GoRoute(path: Routes.welcome, builder: (_, _) => const WelcomeScreen()),
      GoRoute(path: Routes.login, builder: (_, _) => const LoginScreen()),
      GoRoute(path: Routes.register, builder: (_, _) => const RegisterScreen()),
      GoRoute(
        path: Routes.forgotPassword,
        builder: (_, _) => const ForgotPasswordScreen(),
      ),
      GoRoute(
        path: Routes.onboarding,
        builder: (_, _) => const OnboardingScreen(),
      ),
      GoRoute(path: Routes.home, builder: (_, _) => const HomeScreen()),
      GoRoute(path: Routes.settings, builder: (_, _) => const SettingsScreen()),
      GoRoute(path: Routes.outbox, builder: (_, _) => const OutboxScreen()),
      // '/accounts/new' must come before '/accounts/:id' so "new" is not read as an id.
      GoRoute(
        path: Routes.accountNew,
        builder: (_, _) => const AddAccountScreen(),
      ),
      GoRoute(
        path: Routes.accountEditPattern,
        builder: (_, state) =>
            EditAccountScreen(accountId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: Routes.accountDetailPattern,
        builder: (_, state) =>
            AccountDetailScreen(accountId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: Routes.importPattern,
        builder: (_, state) =>
            ImportScreen(accountId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: Routes.importsPattern,
        builder: (_, state) =>
            ImportHistoryScreen(accountId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: Routes.reconcilePattern,
        builder: (_, state) =>
            ReconcileScreen(accountId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: Routes.reconciliationsPattern,
        builder: (_, state) =>
            ReconciliationHistoryScreen(accountId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: Routes.transactionNewPath,
        builder: (_, state) => AddTransactionScreen(
          initialAccountId: state.uri.queryParameters['account'],
        ),
      ),
      GoRoute(path: Routes.bills, builder: (_, _) => const BillsScreen()),
      // '/bills/new' must come before '/bills/:id' so "new" is not read as an id.
      GoRoute(
        path: Routes.billNew,
        builder: (_, _) => const ScheduleFormScreen(),
      ),
      GoRoute(
        path: Routes.billEditPattern,
        builder: (_, state) =>
            ScheduleFormScreen(itemId: state.pathParameters['id']),
      ),
      GoRoute(
        path: Routes.notifications,
        builder: (_, _) => const NotificationsScreen(),
      ),
      GoRoute(
        path: Routes.notificationSettings,
        builder: (_, _) => const NotificationSettingsScreen(),
      ),
      GoRoute(path: Routes.reports, builder: (_, _) => const ReportsScreen()),
      GoRoute(
        path: Routes.aiManager,
        builder: (_, _) => const AiManagerScreen(),
      ),
      GoRoute(
        path: Routes.messageCapture,
        builder: (_, _) => const MessageCaptureScreen(),
      ),
      GoRoute(
        path: Routes.detected,
        builder: (_, _) => const DetectionsScreen(),
      ),
      GoRoute(
        path: Routes.weeklyReview,
        builder: (_, _) => const WeeklyReviewScreen(),
      ),
      GoRoute(
        path: Routes.reportEntriesPath,
        builder: (_, state) {
          final q = state.uri.queryParameters;
          final parts = (q['month'] ?? '').split('-');
          final now = DateTime.now();
          final month = parts.length == 2
              ? DateTime(
                  int.tryParse(parts[0]) ?? now.year,
                  int.tryParse(parts[1]) ?? now.month,
                )
              : DateTime(now.year, now.month);
          return ReportEntriesScreen(
            month: month,
            kind: ReportKind.fromName(q['kind']),
            categoryId: q['category'],
            title: q['name'] ?? 'Entries',
          );
        },
      ),
      GoRoute(path: Routes.debts, builder: (_, _) => const DebtsScreen()),
      // '/debts/new' must come before '/debts/:id' so "new" is not read as an id.
      GoRoute(path: Routes.debtNew, builder: (_, _) => const DebtFormScreen()),
      GoRoute(
        path: Routes.debtPattern,
        builder: (_, state) =>
            DebtDetailScreen(debtId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: Routes.debtEditPattern,
        builder: (_, state) =>
            DebtFormScreen(debtId: state.pathParameters['id']),
      ),
      GoRoute(path: Routes.goals, builder: (_, _) => const GoalsScreen()),
      // '/goals/new' must come before '/goals/:id' so "new" is not read as an id.
      GoRoute(path: Routes.goalNew, builder: (_, _) => const GoalFormScreen()),
      GoRoute(
        path: Routes.goalPattern,
        builder: (_, state) =>
            GoalDetailScreen(goalId: state.pathParameters['id']!),
      ),
      GoRoute(
        path: Routes.goalEditPattern,
        builder: (_, state) =>
            GoalFormScreen(goalId: state.pathParameters['id']),
      ),
      GoRoute(
        path: Routes.transferNewPath,
        builder: (_, state) =>
            TransferScreen(fromAccountId: state.uri.queryParameters['from']),
      ),
    ],
  );

  ref.onDispose(() {
    router.dispose();
    refresh.dispose();
  });
  return router;
});
