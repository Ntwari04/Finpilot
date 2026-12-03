import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/errors/data_failure.dart';
import '../../auth/presentation/auth_providers.dart';
import '../domain/push.dart';

/// Supplied in `main()` once a push provider is configured; until then push is reported as not set up.
final pushServiceProvider = Provider<PushService>(
  (ref) => const NoPushService(),
);

final pushRepositoryProvider = Provider<PushRepository>(
  (ref) =>
      throw UnimplementedError('pushRepositoryProvider must be overridden'),
);

final pushChoiceStoreProvider = Provider<PushChoiceStore>(
  (ref) =>
      throw UnimplementedError('pushChoiceStoreProvider must be overridden'),
);

class PushState {
  const PushState({
    this.isAvailable = false,
    this.enabled = false,
    this.permissionDenied = false,
    this.busy = false,
    this.error,
  });

  final bool isAvailable;
  final bool enabled;
  final bool permissionDenied;
  final bool busy;
  final String? error;

  PushState copyWith({
    bool? enabled,
    bool? permissionDenied,
    bool? busy,
    String? error,
    bool clearError = false,
  }) => PushState(
    isAvailable: isAvailable,
    enabled: enabled ?? this.enabled,
    permissionDenied: permissionDenied ?? this.permissionDenied,
    busy: busy ?? this.busy,
    error: clearError ? null : (error ?? this.error),
  );
}

class PushController extends Notifier<PushState> {
  StreamSubscription<String>? _refreshes;

  PushService get _service => ref.read(pushServiceProvider);

  @override
  PushState build() {
    ref.onDispose(() => _refreshes?.cancel());
    final available = ref.watch(pushServiceProvider).isAvailable;
    if (available) Future.microtask(_loadChoice);
    return PushState(isAvailable: available);
  }

  Future<void> _loadChoice() async {
    final enabled = await ref.read(pushChoiceStoreProvider).read();
    if (ref.mounted) state = state.copyWith(enabled: enabled);
  }

  /// Turns push on for this phone: asks permission, registers the token, remembers the choice.
  Future<void> enable() async {
    if (!state.isAvailable || state.busy) return;
    state = state.copyWith(busy: true, clearError: true);
    try {
      final permission = await _service.requestPermission();
      if (permission != PushPermission.granted) {
        state = state.copyWith(
          busy: false,
          enabled: false,
          permissionDenied: true,
        );
        return;
      }
      final token = await _service.currentToken();
      if (token == null) {
        state = state.copyWith(
          busy: false,
          error:
              'This phone could not be set up for push messages. Try again later.',
        );
        return;
      }
      await ref.read(pushRepositoryProvider).register(token);
      await ref.read(pushChoiceStoreProvider).write(true);
      _listenForRefreshes();
      state = state.copyWith(
        busy: false,
        enabled: true,
        permissionDenied: false,
      );
    } catch (e) {
      state = state.copyWith(busy: false, error: mapDataError(e).message);
    }
  }

  /// Turns push off: this phone stops receiving messages. If FinPilot cannot be reached the switch stays on, so the
  /// screen never says "off" while messages keep arriving.
  Future<void> disable() async {
    if (state.busy) return;
    state = state.copyWith(busy: true, clearError: true);
    try {
      final token = await _service.currentToken();
      if (token != null) {
        await ref.read(pushRepositoryProvider).unregister(token);
      }
      await _service.forgetToken();
      await ref.read(pushChoiceStoreProvider).write(false);
      unawaited(_refreshes?.cancel());
      _refreshes = null;
      state = state.copyWith(busy: false, enabled: false);
    } catch (e) {
      state = state.copyWith(busy: false, error: mapDataError(e).message);
    }
  }

  /// Called after sign-in: if push was on, this phone is registered for the person who just signed in.
  Future<void> syncAfterSignIn() async {
    if (!state.isAvailable) return;
    try {
      if (!await ref.read(pushChoiceStoreProvider).read()) return;
      final token = await _service.currentToken();
      if (token != null) await ref.read(pushRepositoryProvider).register(token);
      _listenForRefreshes();
      if (ref.mounted) state = state.copyWith(enabled: true);
    } catch (_) {
      // Retried at the next sign-in or token refresh; reminders still appear in the app.
    }
  }

  /// Called before signing out: the phone stops receiving this person's reminders, and the next person starts with
  /// push off. Best effort, because sign-out must always work.
  Future<void> releaseForSignOut() async {
    if (!state.isAvailable) return;
    try {
      final token = await _service.currentToken();
      if (token != null) {
        await ref.read(pushRepositoryProvider).unregister(token);
      }
    } catch (_) {
      // The phone is dropped from the old person at the next registration of this token anyway.
    }
    try {
      await _service.forgetToken();
      await ref.read(pushChoiceStoreProvider).write(false);
    } catch (_) {}
    unawaited(_refreshes?.cancel());
    _refreshes = null;
    if (ref.mounted) state = state.copyWith(enabled: false);
  }

  void _listenForRefreshes() {
    _refreshes?.cancel();
    _refreshes = _service.tokenRefreshes.listen((token) async {
      try {
        await ref.read(pushRepositoryProvider).register(token);
      } catch (_) {}
    });
  }
}

final pushControllerProvider = NotifierProvider<PushController, PushState>(
  PushController.new,
);

/// Registers the phone whenever someone signs in. Watched once by the app.
final pushSyncProvider = Provider<void>((ref) {
  ref.listen(authUserProvider, (previous, next) {
    final signedIn = next.asData?.value != null;
    final wasSignedIn = previous?.asData?.value != null;
    if (signedIn && !wasSignedIn) {
      ref.read(pushControllerProvider.notifier).syncAfterSignIn();
    }
  }, fireImmediately: true);
});
