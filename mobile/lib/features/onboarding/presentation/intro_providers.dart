import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/intro_store.dart';

/// Read once in `main()` so the first screen is right. True unless supplied, so nothing shows an introduction
/// by accident.
final introSeenAtStartProvider = Provider<bool>((ref) => true);

/// Supplied in `main()`; null means nothing is remembered.
final introStoreProvider = Provider<IntroStore?>((ref) => null);

class IntroSeen extends Notifier<bool> {
  @override
  bool build() => ref.watch(introSeenAtStartProvider);

  Future<void> markSeen() async {
    if (state) return;
    state = true;
    await ref.read(introStoreProvider)?.markSeen();
  }
}

final introSeenProvider = NotifierProvider<IntroSeen, bool>(IntroSeen.new);
