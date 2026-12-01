import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../core/errors/data_failure.dart';
import '../../../shared/money/money.dart';
import '../../accounts/presentation/accounts_providers.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../budgets/presentation/budget_providers.dart';
import '../../transactions/domain/ledger.dart';
import '../../transactions/presentation/transactions_providers.dart';
import '../domain/connectivity_monitor.dart';
import '../domain/outbox_engine.dart';
import '../domain/outbox_item.dart';
import '../domain/outbox_store.dart';

/// Supplied in `main()` (the encrypted file) or by tests (memory).
final outboxStoreProvider = Provider<OutboxStore>(
  (ref) => throw UnimplementedError('outboxStoreProvider must be overridden'),
);

final connectivityMonitorProvider = Provider<ConnectivityMonitor>(
  (ref) => throw UnimplementedError(
    'connectivityMonitorProvider must be overridden',
  ),
);

/// Whether the outbox retries on its own (a timer, and when the connection returns). Tests turn it off.
final outboxAutoSyncProvider = Provider<bool>((ref) => true);

/// What the screens see of the outbox.
class OutboxSnapshot {
  const OutboxSnapshot({
    this.items = const [],
    this.syncing = false,
    this.recovered = false,
    this.loaded = false,
  });

  final List<OutboxItem> items;
  final bool syncing;

  /// Saved entries could not be read at start-up and were set aside.
  final bool recovered;
  final bool loaded;

  int get pending => items.length;

  /// Entries that need the person: gave up, or were refused by the server.
  int get needAttention => items
      .where(
        (i) =>
            i.state == OutboxState.failed || i.state == OutboxState.needsReview,
      )
      .length;

  List<OutboxItem> forAccount(String accountId) => [
    for (final i in items)
      if (i.involves(accountId)) i,
  ];
}

/// What happened to an entry the person just saved.
enum SaveOutcome {
  /// The server has it.
  sent,

  /// Saved on the phone; it will be sent when the connection allows.
  queued,
}

/// Owns the outbox for the signed-in user: loads it, retries on a timer and when the connection returns, and
/// lets screens queue, retry and discard entries.
class OutboxController extends Notifier<OutboxSnapshot> {
  late OutboxEngine _engine;
  Timer? _timer;
  StreamSubscription<bool>? _connection;
  String? _userId;
  bool _loaded = false;

  @override
  OutboxSnapshot build() {
    _engine = OutboxEngine(
      store: ref.watch(outboxStoreProvider),
      transactions: ref.watch(transactionsRepositoryProvider),
    )..onChanged = _publish;

    ref.onDispose(() {
      _timer?.cancel();
      _connection?.cancel();
      _engine.onChanged = null;
    });

    // Follow the signed-in user. Deferred, because this callback can fire before build has returned.
    ref.listen(authUserProvider, (_, next) {
      final id = next.asData?.value?.id;
      Future.microtask(() => _onUser(id));
    }, fireImmediately: true);

    if (ref.watch(outboxAutoSyncProvider)) {
      _timer = Timer.periodic(const Duration(seconds: 15), (_) {
        if (_engine.hasDueWork) syncDue();
      });
      _connection = ref.watch(connectivityMonitorProvider).onlineChanges.listen((
        online,
      ) {
        // The connection is back: waiting out the backoff no longer makes sense.
        if (online) syncDue(force: true);
      });
    }
    return const OutboxSnapshot();
  }

  void _publish() {
    state = OutboxSnapshot(
      items: _engine.items,
      syncing: _engine.isSyncing,
      recovered: _engine.recoveredFromCorruption,
      loaded: _loaded,
    );
  }

  Future<void> _onUser(String? id) async {
    if (id == null || id == _userId) return;
    _userId = id;
    try {
      await _engine.load(id);
    } catch (_) {
      // Storage unreadable in a way the store did not handle: show an empty queue and a warning.
      _engine.acknowledgeRecovery();
    }
    _loaded = true;
    _publish();
    if (ref.read(outboxAutoSyncProvider)) await syncDue();
  }

  /// A pass over what is due (or, with [force], over everything queued). Refreshes balances and activity if
  /// anything was sent.
  Future<SyncResult> syncDue({bool force = false}) async {
    if (_userId == null) return const SyncResult();
    final result = await _engine.sync(force: force);
    if (result.sent > 0) {
      ref.invalidate(accountsProvider);
      ref.invalidate(activityProvider);
      ref.invalidate(budgetStatusProvider);
    }
    return result;
  }

  String get _requireUser {
    final id = _userId ?? ref.read(authUserProvider).asData?.value?.id;
    if (id == null) throw StateError('Not signed in.');
    return id;
  }

  /// Saves a transaction on the phone. [operationId] is the id the caller already used (or would have used)
  /// to send it, so if the send actually reached the server before the connection dropped, sending it again
  /// later is recognised and recorded once.
  Future<void> enqueuePost({
    required String operationId,
    required String accountId,
    required Money amount,
    required TransactionType type,
    required DateTime date,
    String? description,
    String? categoryId,
  }) async {
    await _ensureLoaded();
    await _engine.enqueue(
      OutboxItem.post(
        id: operationId,
        userId: _requireUser,
        accountId: accountId,
        amount: amount,
        type: type,
        date: date,
        createdAt: DateTime.now(),
        description: description,
        categoryId: categoryId,
      ),
    );
  }

  Future<void> enqueueTransfer({
    required String operationId,
    required String fromAccountId,
    required String toAccountId,
    required Money amount,
    required DateTime date,
    String? description,
  }) async {
    await _ensureLoaded();
    await _engine.enqueue(
      OutboxItem.transfer(
        id: operationId,
        userId: _requireUser,
        fromAccountId: fromAccountId,
        toAccountId: toAccountId,
        amount: amount,
        date: date,
        createdAt: DateTime.now(),
        description: description,
      ),
    );
  }

  /// Makes sure the saved entries are loaded before something is added, so an entry saved right at start-up
  /// cannot be lost behind the load.
  Future<void> _ensureLoaded() async {
    if (_loaded) return;
    await _onUser(_requireUser);
  }

  /// Tries one entry again right now.
  Future<void> retry(String id) async {
    await _engine.retry(id);
    await syncDue(force: true);
  }

  /// Retries everything that gave up or was refused, and sends everything that is waiting.
  Future<void> sendAllNow() async {
    await _engine.retryAllStuck();
    await syncDue(force: true);
  }

  /// Deletes an entry that was never sent.
  Future<void> discard(String id) => _engine.discard(id);

  /// Forgets everything on this phone. Used when signing out with unsent entries, after the person agreed.
  Future<void> clearForSignOut() async {
    await _engine.clear();
    _userId = null;
    _loaded = false;
  }

  void acknowledgeRecovery() => _engine.acknowledgeRecovery();
}

final outboxControllerProvider =
    NotifierProvider<OutboxController, OutboxSnapshot>(OutboxController.new);

/// Sends a transaction now if the phone is online; if it is offline, or the connection fails, saves it on
/// the phone to send later. Server refusals (invalid details, archived account ...) are thrown as
/// [DataFailure] so the form can show them: they are not something to queue.
Future<SaveOutcome> saveOrQueuePost(
  WidgetRef ref, {
  required String operationId,
  required String accountId,
  required Money amount,
  required TransactionType type,
  required DateTime date,
  String? description,
  String? categoryId,
}) async {
  Future<SaveOutcome> queue() async {
    try {
      await ref
          .read(outboxControllerProvider.notifier)
          .enqueuePost(
            operationId: operationId,
            accountId: accountId,
            amount: amount,
            type: type,
            date: date,
            description: description,
            categoryId: categoryId,
          );
    } catch (_) {
      throw const DataFailure(
        DataFailureCode.unknown,
        'This could not be saved on your phone. Free up some space and try again.',
      );
    }
    return SaveOutcome.queued;
  }

  if (!await ref.read(connectivityMonitorProvider).isOnline()) return queue();
  try {
    await ref
        .read(transactionsRepositoryProvider)
        .post(
          operationId: operationId,
          accountId: accountId,
          amount: amount,
          type: type,
          date: date,
          description: description,
          categoryId: categoryId,
        );
    return SaveOutcome.sent;
  } on DataFailure catch (e) {
    if (e.code != DataFailureCode.network) rethrow;
    // The request may or may not have reached the server. Queueing it with the same operation id is safe
    // either way.
    return queue();
  }
}

Future<SaveOutcome> saveOrQueueTransfer(
  WidgetRef ref, {
  required String operationId,
  required String fromAccountId,
  required String toAccountId,
  required Money amount,
  required DateTime date,
  String? description,
}) async {
  Future<SaveOutcome> queue() async {
    try {
      await ref
          .read(outboxControllerProvider.notifier)
          .enqueueTransfer(
            operationId: operationId,
            fromAccountId: fromAccountId,
            toAccountId: toAccountId,
            amount: amount,
            date: date,
            description: description,
          );
    } catch (_) {
      throw const DataFailure(
        DataFailureCode.unknown,
        'This could not be saved on your phone. Free up some space and try again.',
      );
    }
    return SaveOutcome.queued;
  }

  if (!await ref.read(connectivityMonitorProvider).isOnline()) return queue();
  try {
    await ref
        .read(transactionsRepositoryProvider)
        .transfer(
          operationId: operationId,
          fromAccountId: fromAccountId,
          toAccountId: toAccountId,
          amount: amount,
          date: date,
          description: description,
        );
    return SaveOutcome.sent;
  } on DataFailure catch (e) {
    if (e.code != DataFailureCode.network) rethrow;
    return queue();
  }
}

/// A fresh operation id for a new entry.
String newOperationId() => const Uuid().v4();

/// Message shown after an entry was saved on the phone instead of being sent.
const kSavedOfflineMessage =
    'You are offline. Saved on this phone; it will be sent when you are back online.';
