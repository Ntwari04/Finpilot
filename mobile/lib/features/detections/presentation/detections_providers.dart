import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/presentation/auth_providers.dart';
import '../domain/detected_transaction.dart';

/// Supplied in `main()` (real Supabase) or by tests (fakes).
final detectionsRepositoryProvider = Provider<DetectionsRepository>(
  (ref) => throw UnimplementedError(
    'detectionsRepositoryProvider must be overridden',
  ),
);

final messageKeyProvider = FutureProvider.autoDispose<MessageKeyStatus>(
  (ref) => ref.watch(detectionsRepositoryProvider).keyStatus(),
);

final messageBalanceProvider = FutureProvider.autoDispose
    .family<MessageBalance?, String>(
      (ref, accountId) =>
          ref.watch(detectionsRepositoryProvider).balanceCheck(accountId),
    );

/// Where a shortcut sends messages. Supplied in `main()` from the build configuration.
final messageEndpointProvider = Provider<String>((ref) => '');

final detectedProvider = FutureProvider.autoDispose
    .family<List<DetectedTransaction>, DetectionStatus>((ref, status) async {
      final user = await ref.watch(authUserProvider.future);
      if (user == null) return const [];
      return ref.watch(detectionsRepositoryProvider).list(status);
    });
