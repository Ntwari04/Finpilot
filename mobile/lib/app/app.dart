import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/push/presentation/push_providers.dart';
import 'keyboard_dismiss.dart';
import 'push_taps.dart';
import 'router.dart';
import 'theme.dart';

class FinPilotApp extends ConsumerWidget {
  const FinPilotApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(pushSyncProvider);
    ref.watch(pushTapsProvider);
    return MaterialApp.router(
      title: 'FinPilot',
      theme: AppTheme.dark(),
      scrollBehavior: const AppScrollBehavior(),
      builder: (context, child) => TapToDismissKeyboard(child: child!),
      routerConfig: ref.watch(routerProvider),
    );
  }
}

/// Shown instead of the app when build-time configuration is missing or unsafe.
class ConfigErrorApp extends StatelessWidget {
  const ConfigErrorApp({super.key, required this.problems});

  final List<String> problems;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'FinPilot',
      theme: AppTheme.dark(),
      home: Scaffold(
        appBar: AppBar(title: const Text('FinPilot is not configured')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            for (final p in problems)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(p),
              ),
            const SizedBox(height: 8),
            const Text(
              'Run with --dart-define=SUPABASE_URL=... --dart-define=SUPABASE_ANON_KEY=...',
            ),
          ],
        ),
      ),
    );
  }
}
