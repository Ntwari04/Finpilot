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
