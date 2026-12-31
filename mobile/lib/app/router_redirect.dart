/// Where the app is in its session lifecycle.
enum SessionStatus { loading, signedOut, signedIn }

class Routes {
  Routes._();

  static const splash = '/splash';
  static const welcome = '/welcome';
  static const login = '/login';
  static const register = '/register';
  static const forgotPassword = '/forgot-password';
  static const onboarding = '/onboarding';
  static const home = '/home';
  static const settings = '/settings';
  static const outbox = '/outbox';
  static const accountNew = '/accounts/new';
  static const accountDetailPattern = '/accounts/:id';
  static const importPattern = '/accounts/:id/import';
  static const importsPattern = '/accounts/:id/imports';
  static const reconcilePattern = '/accounts/:id/reconcile';
  static const reconciliationsPattern = '/accounts/:id/reconciliations';
  static const transactionNewPath = '/transactions/new';
  static const transferNewPath = '/transfers/new';
  static const bills = '/bills';
  static const billNew = '/bills/new';
  static const billEditPattern = '/bills/:id';
  static const goals = '/goals';
  static const goalNew = '/goals/new';
  static const goalPattern = '/goals/:id';
  static const goalEditPattern = '/goals/:id/edit';
  static const notifications = '/notifications';
  static const notificationSettings = '/notifications/settings';
  static const debts = '/debts';
  static const debtNew = '/debts/new';
  static const debtPattern = '/debts/:id';
  static const debtEditPattern = '/debts/:id/edit';
  static const reports = '/reports';
  static const aiManager = '/ai';
  static const weeklyReview = '/ai/review';
  static const detected = '/detected';
  static const messageCapture = '/detected/setup';
  static const reportEntriesPath = '/reports/entries';

  static String accountDetail(String id) => '/accounts/$id';
  static const accountEditPattern = '/accounts/:id/edit';
  static String accountEdit(String id) => '/accounts/$id/edit';

  /// Where a reminder about [entityType] leads, from the inbox or a tapped notification.
  static String forReminder(String entityType, String entityId) =>
      switch (entityType) {
        'account' => accountDetail(entityId),
        'debt' => debt(entityId),
        'savings_goal' => goal(entityId),
        'budget_allocation' => reports,
        'recurring_occurrence' => bills,
        _ => notifications,
      };
  static String billEdit(String id) => '/bills/$id';
  static String goal(String id) => '/goals/$id';
  static String goalEdit(String id) => '/goals/$id/edit';
  static String debt(String id) => '/debts/$id';
  static String reportEntries({
    required DateTime month,
    required String kind,
    required String? categoryId,
    required String name,
  }) => Uri(
    path: reportEntriesPath,
    queryParameters: {
      'month':
          '${month.year.toString().padLeft(4, '0')}-${month.month.toString().padLeft(2, '0')}',
      'kind': kind,
      'category': ?categoryId,
      'name': name,
    },
  ).toString();
  static String debtEdit(String id) => '/debts/$id/edit';
  static String importStatement(String id) => '/accounts/$id/import';
  static String imports(String id) => '/accounts/$id/imports';
  static String reconcile(String id) => '/accounts/$id/reconcile';
  static String reconciliations(String id) => '/accounts/$id/reconciliations';

  static String transactionNew({String? accountId}) => accountId == null
      ? transactionNewPath
      : Uri(
          path: transactionNewPath,
          queryParameters: {'account': accountId},
        ).toString();

  static String transferNew({String? fromAccountId}) => fromAccountId == null
      ? transferNewPath
      : Uri(
          path: transferNewPath,
          queryParameters: {'from': fromAccountId},
        ).toString();

  /// Reachable without a session.
  static const publicRoutes = {welcome, login, register, forgotPassword};
}

/// Pure routing rule, kept free of Flutter and Riverpod so it can be tested exhaustively.
///
/// [onboardingCompleted] is null while the profile is loading, failed to load, or does not exist.
/// Returns the location to redirect to, or null to stay where we are.
String? computeRedirect({
  required SessionStatus session,
  required bool? onboardingCompleted,
  required String location,
  bool introSeen = true,
}) {
  switch (session) {
    case SessionStatus.loading:
      return location == Routes.splash ? null : Routes.splash;

    case SessionStatus.signedOut:
      if (Routes.publicRoutes.contains(location)) return null;
      return introSeen ? Routes.login : Routes.welcome;

    case SessionStatus.signedIn:
      if (onboardingCompleted == null) {
        // Profile still loading (or failed): the splash screen shows progress or a retry.
        return location == Routes.splash ? null : Routes.splash;
      }
      if (!onboardingCompleted) {
        return location == Routes.onboarding ? null : Routes.onboarding;
      }
      const authOnly = {
        Routes.splash,
        Routes.welcome,
        Routes.login,
        Routes.register,
        Routes.forgotPassword,
        Routes.onboarding,
      };
      return authOnly.contains(location) ? Routes.home : null;
  }
}
