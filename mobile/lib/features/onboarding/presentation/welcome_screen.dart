import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/design_tokens.dart';
import '../../../app/router_redirect.dart';
import '../../../core/config/app_config.dart';
import '../../../shared/widgets/finance_art.dart';
import '../../../shared/widgets/surfaces.dart';
import '../../../shared/widgets/safe_padding.dart';
import 'intro_providers.dart';

class _IntroPage {
  const _IntroPage(this.art, this.title, this.body);

  final FinanceArtKind art;
  final String title;
  final String body;
}

/// Plain-language explanation of what FinPilot does and how it handles data (PRD 6.1). It deliberately
/// describes only what is true today: no bank connections are claimed.
const introPages = [
  _IntroPage(
    FinanceArtKind.coins,
    'See where your money is',
    'FinPilot keeps one record of your cash, mobile-money, bank and savings accounts in Rwandan francs, '
        'so every balance can be traced back to the transactions behind it.',
  ),
  _IntroPage(
    FinanceArtKind.ledger,
    'You decide what gets recorded',
    'Add transactions yourself or import a statement file. Entries you make offline are saved on your '
        'phone and sent once, even if the connection drops. Nothing is read from your messages unless you '
        'choose to turn that on later, and you can always carry on without it.',
  ),
  _IntroPage(
    FinanceArtKind.shield,
    'Your data stays yours',
    'Only you can see your records. Corrections are added as new entries, so history is never silently '
        'rewritten. You can delete your account at any time: it becomes read-only for 30 days in case you '
        'change your mind, then everything is permanently removed.',
  ),
];

class WelcomeScreen extends ConsumerStatefulWidget {
  const WelcomeScreen({super.key});

  @override
  ConsumerState<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends ConsumerState<WelcomeScreen> {
  final _controller = PageController();
  int _index = 0;

  bool get _isLast => _index == introPages.length - 1;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _show(int page) => _controller.animateToPage(
    page,
    duration: const Duration(milliseconds: 250),
    curve: Curves.easeOut,
  );

  Future<void> _leave({required bool createAccount}) async {
    final router = GoRouter.of(context);
    await ref.read(introSeenProvider.notifier).markSeen();
    router.go(Routes.login);
    // On top of sign-in, so that Back leads there.
    if (createAccount) router.push(Routes.register);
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
                // Nothing left to skip on the last slide; keep the space so the art does not jump.
                child: Visibility(
                  visible: !_isLast,
                  maintainSize: true,
                  maintainAnimation: true,
                  maintainState: true,
                  child: TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.textMuted,
                      minimumSize: const Size(64, 48),
                    ),
                    onPressed: _isLast
                        ? null
                        : () => _show(introPages.length - 1),
                    child: const Text('Skip'),
                  ),
                ),
              ),
            ),
            Expanded(
              child: PageView.builder(
                controller: _controller,
                itemCount: introPages.length,
                onPageChanged: (i) => setState(() => _index = i),
                itemBuilder: (context, i) {
                  final page = introPages[i];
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
                for (var i = 0; i < introPages.length; i++)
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
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FilledButton(
                    style: glowButtonStyle(),
                    onPressed: !_isLast
                        ? () => _show(_index + 1)
                        : () => _leave(createAccount: AppConfig.signupOpen),
                    child: Text(
                      !_isLast
                          ? 'Next'
                          : AppConfig.signupOpen
                          ? 'Create an account'
                          : 'Sign in',
                    ),
                  ),
                  if (AppConfig.signupOpen)
                    TextButton(
                      onPressed: () => _leave(createAccount: false),
                      child: const Text('I already have an account'),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
