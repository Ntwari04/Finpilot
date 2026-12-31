import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/design_tokens.dart';
import '../../../app/router_redirect.dart';
import '../../../shared/widgets/finance_art.dart';
import '../../../shared/widgets/safe_padding.dart';
import '../../../shared/widgets/surfaces.dart';
import '../../profile/domain/profile_repository.dart';
import '../../profile/presentation/profile_providers.dart';

/// Shown once per account, after the first sign-in: the app is empty until there is an account to record against.
class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key});

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  bool _busy = false;

  Future<void> _finish({required bool addAccount}) async {
    if (_busy) return;
    setState(() => _busy = true);
    final router = GoRouter.of(context);
    try {
      await ref.read(profileRepositoryProvider).completeOnboarding();
      // Reloading the profile makes the router move on to the home screen.
      ref.invalidate(profileProvider);
      if (!addAccount) return;
      await ref.read(profileProvider.future);
      router.go(Routes.home);
      router.push(Routes.accountNew);
    } on ProfileFailure catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24).plusBottomInset(context),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(
                    height: 220,
                    child: Appear(child: FinanceArt(FinanceArtKind.ledger)),
                  ),
                  const SizedBox(height: 24),
                  Semantics(
                    header: true,
                    child: Text(
                      'Add your first account',
                      style: theme.textTheme.displaySmall?.copyWith(
                        height: 1.12,
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'Start with the money you have today: cash, mobile money, a bank or savings account. '
                    'You can add more at any time.',
                    style: theme.textTheme.bodyLarge?.copyWith(
                      color: AppColors.textMuted,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 32),
                  FilledButton(
                    style: glowButtonStyle(),
                    onPressed: _busy ? null : () => _finish(addAccount: true),
                    child: _busy
                        ? const SizedBox(
                            height: 20,
                            width: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('Add an account'),
                  ),
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: _busy ? null : () => _finish(addAccount: false),
                    child: const Text('I will do it later'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
