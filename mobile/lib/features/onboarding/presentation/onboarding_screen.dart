import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/design_tokens.dart';
import '../../../shared/widgets/finance_art.dart';
import '../../../shared/widgets/surfaces.dart';
import '../../profile/domain/profile_repository.dart';
import '../../profile/presentation/profile_providers.dart';
import '../../../shared/widgets/safe_padding.dart';

class _OnboardingPage {
  const _OnboardingPage(this.art, this.title, this.body);

  final FinanceArtKind art;
  final String title;
  final String body;
}

/// Plain-language explanation of what FinPilot does and how it handles data (PRD 6.1). It deliberately
/// describes only what is true today: no bank connections are claimed.
const onboardingPages = [
  _OnboardingPage(
    FinanceArtKind.coins,
    'See where your money is',
    'FinPilot keeps one record of your cash, mobile-money, bank and savings accounts in Rwandan francs, '
        'so every balance can be traced back to the transactions behind it.',
  ),
  _OnboardingPage(
    FinanceArtKind.ledger,
    'You decide what gets recorded',
    'Add transactions yourself or import a statement file. Entries you make offline are saved on your '
        'phone and sent once, even if the connection drops. Nothing is read from your messages unless you '
        'choose to turn that on later, and you can always carry on without it.',
  ),
  _OnboardingPage(
    FinanceArtKind.shield,
    'Your data stays yours',
    'Only you can see your records. Corrections are added as new entries, so history is never silently '
        'rewritten. You can delete your account at any time: it becomes read-only for 30 days in case you '
        'change your mind, then everything is permanently removed.',
  ),
];

class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key});

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  final _controller = PageController();
  int _index = 0;
  bool _busy = false;

  bool get _isLast => _index == onboardingPages.length - 1;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _finish() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await ref.read(profileRepositoryProvider).completeOnboarding();
      // Reloading the profile makes the router move on to the home screen.
      ref.invalidate(profileProvider);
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

  void _next() {
    if (_isLast) {
      _finish();
    } else {
      _controller.nextPage(
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.textMuted,
                    minimumSize: const Size(64, 48),
                  ),
                  onPressed: _busy ? null : _finish,
                  child: const Text('Skip'),
                ),
              ),
            ),
            Expanded(
              child: PageView.builder(
                controller: _controller,
                itemCount: onboardingPages.length,
                onPageChanged: (i) => setState(() => _index = i),
                itemBuilder: (context, i) {
                  final page = onboardingPages[i];
                  return LayoutBuilder(
                    builder: (context, box) => SingleChildScrollView(
                      // The artwork's glow reaches past its box.
                      clipBehavior: Clip.none,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 28,
                      ).plusBottomInset(context),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            height: (box.maxHeight * 0.58).clamp(160.0, 480.0),
                            width: double.infinity,
                            child: Appear(child: FinanceArt(page.art)),
                          ),
                          const SizedBox(height: 20),
                          Semantics(
                            header: true,
                            child: Text(
                              page.title,
                              style: theme.textTheme.displaySmall?.copyWith(
                                height: 1.12,
                              ),
                            ),
                          ),
                          const SizedBox(height: 14),
                          Text(
                            page.body,
                            style: theme.textTheme.bodyLarge?.copyWith(
                              color: AppColors.textMuted,
                              height: 1.5,
                            ),
                          ),
                          const SizedBox(height: 16),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var i = 0; i < onboardingPages.length; i++)
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    width: i == _index ? 26 : 8,
                    height: 8,
                    margin: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(4),
                      color: i == _index
                          ? AppColors.primary
                          : AppColors.mutedGreen,
                    ),
                  ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
              child: FilledButton(
                style: glowButtonStyle(),
                onPressed: _busy ? null : _next,
                child: _busy
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(_isLast ? 'Get started' : 'Next'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
