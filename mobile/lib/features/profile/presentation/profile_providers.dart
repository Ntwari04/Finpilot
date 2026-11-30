import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/presentation/auth_providers.dart';
import '../domain/profile_repository.dart';

final profileRepositoryProvider = Provider<ProfileRepository>(
  (ref) =>
      throw UnimplementedError('profileRepositoryProvider must be overridden'),
);

/// The signed-in user's profile. Rebuilds whenever the user changes; call `ref.invalidate` after changing it.
final profileProvider = FutureProvider<Profile?>((ref) async {
  final user = await ref.watch(authUserProvider.future);
  if (user == null) return null;
  return ref.watch(profileRepositoryProvider).fetch();
});

/// True while account deletion is pending. The database refuses writes in that state; the UI uses this to
/// disable the buttons up front instead of letting people fill in a form that cannot be saved.
final readOnlyProvider = Provider<bool>(
  (ref) => ref.watch(profileProvider).asData?.value?.isDeletionPending ?? false,
);
