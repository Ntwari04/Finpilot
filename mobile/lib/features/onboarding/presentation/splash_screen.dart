import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/widgets/finance_art.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../profile/presentation/profile_providers.dart';

/// Shown while the stored session and the profile are loading, and when the profile cannot be loaded.
class SplashScreen extends ConsumerWidget {
  const SplashScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authUserProvider);
    final profile = ref.watch(profileProvider);

    final signedIn = auth.hasValue && auth.requireValue != null;
    final profileMissing =
        signedIn && profile.hasValue && profile.requireValue == null;
    final failed = signedIn && (profile.hasError || profileMissing);

    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: failed
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'We could not load your profile.',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: () => ref.invalidate(profileProvider),
                      child: const Text('Try again'),
                    ),
                    const SizedBox(height: 8),
                    TextButton(
                      onPressed: () =>
                          ref.read(authRepositoryProvider).signOut(),
                      child: const Text('Sign out'),
                    ),
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(
                      height: 180,
                      width: 240,
                      child: FinanceArt(FinanceArtKind.coins),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'FinPilot',
                      style: Theme.of(context).textTheme.displaySmall,
                    ),
                    const SizedBox(height: 24),
                    const CircularProgressIndicator(semanticsLabel: 'Loading'),
                  ],
                ),
        ),
      ),
    );
  }
}
