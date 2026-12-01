import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app/app.dart';
import 'core/config/app_config.dart';
import 'core/security/secure_session_storage.dart';
import 'features/accounts/data/supabase_accounts_repository.dart';
import 'features/accounts/presentation/accounts_providers.dart';
import 'features/auth/data/supabase_auth_repository.dart';
import 'features/auth/presentation/auth_providers.dart';
import 'features/imports/data/supabase_import_repository.dart';
import 'features/imports/presentation/import_providers.dart';
import 'features/profile/data/supabase_profile_repository.dart';
import 'features/reconciliation/data/supabase_reconciliation_repository.dart';
import 'features/reconciliation/presentation/reconciliation_providers.dart';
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

  await Supabase.initialize(
    url: config.supabaseUrl,
    publishableKey: config.supabaseAnonKey,
    authOptions: FlutterAuthClientOptions(localStorage: SecureSessionStorage()),
  );
  final client = Supabase.instance.client;

  runApp(
    ProviderScope(
      overrides: [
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
        importRepositoryProvider.overrideWithValue(
          SupabaseImportRepository(client),
        ),
      ],
      child: const FinPilotApp(),
    ),
  );
}
