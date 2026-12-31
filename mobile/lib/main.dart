import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app/app.dart';
import 'core/config/app_config.dart';
import 'core/network/timeout_http_client.dart';
import 'core/security/app_secure_storage.dart';
import 'core/security/fresh_install.dart';
import 'core/security/secure_session_storage.dart';
import 'features/accounts/data/supabase_accounts_repository.dart';
import 'features/accounts/presentation/accounts_providers.dart';
import 'features/auth/data/supabase_auth_repository.dart';
import 'features/auth/presentation/auth_providers.dart';
import 'features/bills/data/supabase_recurring_repository.dart';
import 'features/bills/presentation/bills_providers.dart';
import 'features/budgets/data/supabase_budget_repository.dart';
import 'features/ai/data/supabase_ai_repository.dart';
import 'features/ai/presentation/ai_providers.dart';
import 'features/detections/data/supabase_detections_repository.dart';
import 'features/detections/presentation/detections_providers.dart';
import 'features/debts/data/supabase_debts_repository.dart';
import 'features/debts/presentation/debts_providers.dart';
import 'features/reports/data/supabase_reports_repository.dart';
import 'features/reports/presentation/reports_providers.dart';
import 'features/goals/data/supabase_goals_repository.dart';
import 'features/notifications/data/supabase_notifications_repository.dart';
import 'features/notifications/presentation/notifications_providers.dart';
import 'features/goals/presentation/goals_providers.dart';
import 'features/budgets/presentation/budget_providers.dart';
import 'features/imports/data/supabase_import_repository.dart';
import 'features/imports/presentation/import_providers.dart';
import 'features/profile/data/supabase_profile_repository.dart';
import 'features/onboarding/data/secure_intro_store.dart';
import 'features/onboarding/presentation/intro_providers.dart';
import 'features/push/data/firebase_push_service.dart';
import 'features/push/data/supabase_push_repository.dart';
import 'features/push/domain/push.dart';
import 'features/push/presentation/push_providers.dart';
import 'features/reconciliation/data/supabase_reconciliation_repository.dart';
import 'features/reconciliation/presentation/reconciliation_providers.dart';
import 'features/outbox/data/device_services.dart';
import 'features/outbox/domain/outbox_store.dart';
import 'features/outbox/presentation/outbox_providers.dart';
import 'features/profile/presentation/profile_providers.dart';
import 'features/transactions/data/supabase_transactions_repository.dart';
import 'features/transactions/presentation/transactions_providers.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final config = AppConfig.fromEnvironment();
  if (!config.isValid) {
    runApp(ConfigErrorApp(problems: config.problems));
    return;
  }

  final supportDir = await getApplicationSupportDirectory();
  if (Platform.isIOS) {
    await clearKeychainAfterReinstall(
      directory: supportDir,
      storage: appSecureStorage,
    );
  }

  await Supabase.initialize(
    url: config.supabaseUrl,
    publishableKey: config.supabaseAnonKey,
    httpClient: TimeoutHttpClient(),
    authOptions: FlutterAuthClientOptions(localStorage: SecureSessionStorage()),
  );
  final client = Supabase.instance.client;

  // Entries saved while offline live in an encrypted file in the app's private folder; the key is in the
  // platform keystore.
  final outboxStore = EncryptedFileOutboxStore(
    directory: Directory('${supportDir.path}${Platform.pathSeparator}outbox'),
    keys: SecureOutboxKeyStore(),
  );

  // Push needs the Firebase client config. A build without it (no google-services.json) simply has no push, and the
  // settings screen says so; nothing else changes.
  PushService pushService = const NoPushService();
  try {
    await Firebase.initializeApp();
    pushService = FirebasePushService();
  } catch (_) {
    // Stay with NoPushService.
  }

  final introStore = SecureIntroStore();
  final introSeen = await introStore.read();

  runApp(
    ProviderScope(
      // Riverpod retries a failed provider up to 10 times and shows it as "loading" meanwhile; with a dead connection that
      // is minutes of spinner. Every screen already has an error state with a Try again button, so fail once and show it.
      retry: (retryCount, error) => null,
      overrides: [
        introSeenAtStartProvider.overrideWithValue(introSeen),
        introStoreProvider.overrideWithValue(introStore),
        authRepositoryProvider.overrideWithValue(
          SupabaseAuthRepository(client),
        ),
        profileRepositoryProvider.overrideWithValue(
          SupabaseProfileRepository(client),
        ),
        accountsRepositoryProvider.overrideWithValue(
          SupabaseAccountsRepository(client),
        ),
        transactionsRepositoryProvider.overrideWithValue(
          SupabaseTransactionsRepository(client),
        ),
        reconciliationRepositoryProvider.overrideWithValue(
          SupabaseReconciliationRepository(client),
        ),
        budgetRepositoryProvider.overrideWithValue(
          SupabaseBudgetRepository(client),
        ),
        notificationsRepositoryProvider.overrideWithValue(
          SupabaseNotificationsRepository(client),
        ),
        debtsRepositoryProvider.overrideWithValue(
          SupabaseDebtsRepository(client),
        ),
        messageEndpointProvider.overrideWithValue(
          '${config.supabaseUrl}/functions/v1/receive-message',
        ),
        aiRepositoryProvider.overrideWithValue(SupabaseAiRepository(client)),
        detectionsRepositoryProvider.overrideWithValue(
          SupabaseDetectionsRepository(client),
        ),
        reportsRepositoryProvider.overrideWithValue(
          SupabaseReportsRepository(client),
        ),
        goalsRepositoryProvider.overrideWithValue(
          SupabaseGoalsRepository(client),
        ),
        recurringRepositoryProvider.overrideWithValue(
          SupabaseRecurringRepository(client),
        ),
        pushRepositoryProvider.overrideWithValue(
          SupabasePushRepository(client),
        ),
        pushChoiceStoreProvider.overrideWithValue(SecurePushChoiceStore()),
        pushServiceProvider.overrideWithValue(pushService),
        outboxStoreProvider.overrideWithValue(outboxStore),
        connectivityMonitorProvider.overrideWithValue(
          ConnectivityPlusMonitor(),
        ),
        importRepositoryProvider.overrideWithValue(
          SupabaseImportRepository(client),
        ),
      ],
      child: const FinPilotApp(),
    ),
  );
}
