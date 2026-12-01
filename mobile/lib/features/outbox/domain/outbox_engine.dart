import '../../../core/errors/data_failure.dart';
import '../../../shared/money/money.dart';
import '../../transactions/domain/transactions_repository.dart';
import 'outbox_item.dart';
import 'outbox_store.dart';

/// What one pass of [OutboxEngine.sync] did.
class SyncResult {
  const SyncResult({
    this.sent = 0,
    this.needsReview = 0,
    this.offline = false,
    this.busy = false,
  });

  /// Entries the server accepted (and that are now removed from the queue).
  final int sent;

  /// Entries the server refused; they wait for the person's decision.
  final int needsReview;

  /// The pass stopped early because the connection is down.
  final bool offline;

  /// Another pass was already running, so nothing was done.
  final bool busy;
}

/// Sends queued entries to the server, one at a time and in the order they were saved.
///
/// The rules, in one place:
///  * Every entry is sent with its own fixed operation id, so a repeat (after a lost connection, an app
///    restart, a double trigger) returns the original result and can never post twice.
///  * A connection problem keeps the entry queued and retries later with exponential backoff, up to
///    [maxAttempts] automatic tries; then it becomes `failed` and waits for the person.
///  * The server refusing an entry (archived account, invalid details, read-only account ...) is final: it
///    becomes `needsReview`. It is never retried automatically, never edited, never dropped.
///  * An entry is removed only after the server accepted it.
///  * A save to disk always happens before the change is shown, so what the screen says is what survives a
///    crash.
class OutboxEngine {
  OutboxEngine({
    required this.store,
    required this.transactions,
    DateTime Function()? now,
    this.maxAttempts = 8,
    this.onChanged,
  }) : _now = now ?? DateTime.now;

  final OutboxStore store;
  final TransactionsRepository transactions;
  final DateTime Function() _now;
  final int maxAttempts;

  /// Called whenever [items] changes, so a screen can redraw.
  void Function()? onChanged;

  List<OutboxItem> _items = [];
  bool _syncing = false;
  bool _recovered = false;

  List<OutboxItem> get items => List.unmodifiable(_items);
  bool get isSyncing => _syncing;

  /// True if saved entries could not be read at start-up (see [OutboxLoad.recovered]).
  bool get recoveredFromCorruption => _recovered;

  void acknowledgeRecovery() {
    _recovered = false;
    onChanged?.call();
  }

  /// Loads the saved entries of [userId]. Entries saved by anyone else on this phone are removed: they must
  /// never be shown to, or sent by, a different account.
  Future<void> load(String userId) async {
    final loaded = await store.load();
    if (loaded.recovered) _recovered = true;
    final mine = [
      for (final i in loaded.items)
        if (i.userId == userId)
          i.state == OutboxState.syncing
              ? i.copyWith(state: OutboxState.queued)
              : i,
    ]..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    _items = mine;
    if (mine.length != loaded.items.length) await _persist();
    onChanged?.call();
  }

  /// Saves [item] on the phone. Returns false if an entry with the same id is already queued (a repeat).
  /// Throws if it could not be saved to disk, in which case nothing was queued.
  Future<bool> enqueue(OutboxItem item) async {
    if (_items.any((i) => i.id == item.id)) return false;
    _items = [..._items, item]
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    try {
      await _persist();
    } catch (_) {
      _items = [
        for (final i in _items)
          if (i.id != item.id) i,
      ];
      onChanged?.call();
      rethrow;
    }
    onChanged?.call();
    return true;
  }

  bool _isDue(OutboxItem item, bool force) {
    if (item.state != OutboxState.queued) return false;
    if (force) return true;
    final at = item.nextAttemptAt;
    return at == null || !at.isAfter(_now());
  }

  /// True if [sync] without `force` would send something now.
  bool get hasDueWork => _items.any((i) => _isDue(i, false));

  /// The earliest time an automatic retry is due, or null if nothing is waiting on the clock.
  DateTime? get nextWakeUp {
    DateTime? earliest;
    for (final i in _items) {
      if (i.state != OutboxState.queued) continue;
      final at = i.nextAttemptAt ?? _now();
      if (earliest == null || at.isBefore(earliest)) earliest = at;
    }
    return earliest;
  }

  /// One pass over the entries that are due. With [force] (the person pressed "send now") entries waiting
  /// for their backoff are tried immediately; entries that failed or need review are not touched.
  Future<SyncResult> sync({bool force = false}) async {
    if (_syncing) return const SyncResult(busy: true);
    _syncing = true;
    onChanged?.call();
    var sent = 0;
    var review = 0;
    var offline = false;
    try {
      final due = [
        for (final i in _items)
          if (_isDue(i, force)) i.id,
      ];
      for (final id in due) {
        final current = _find(id);
        if (current == null || !_isDue(current, force)) continue;

        _replace(current.copyWith(state: OutboxState.syncing));
        onChanged?.call();

        try {
          await _send(current);
          _items = [
            for (final i in _items)
              if (i.id != id) i,
          ];
          sent++;
          // If this save fails the entry stays on disk and is repeated on the next launch, which the server
          // answers with the original result. So the failure is harmless and is not surfaced.
          await _persistQuietly();
        } catch (e) {
          final failure = mapDataError(e);
          final updated = _afterFailure(current, failure);
          _replace(updated);
          if (updated.state == OutboxState.needsReview) review++;
          await _persistQuietly();
          if (failure.code == DataFailureCode.network) {
            offline = true;
            onChanged?.call();
            break;
          }
        }
        onChanged?.call();
      }
    } finally {
      _syncing = false;
      onChanged?.call();
    }
    return SyncResult(sent: sent, needsReview: review, offline: offline);
  }

  OutboxItem _afterFailure(OutboxItem item, DataFailure failure) {
    switch (failure.code) {
      case DataFailureCode.network:
      case DataFailureCode.unknown:
        final attempts = item.attempts + 1;
        if (attempts >= maxAttempts) {
          return item.copyWith(
            state: OutboxState.failed,
            attempts: attempts,
            clearNextAttempt: true,
            message:
                'Could not be sent after $attempts tries. Check your connection, then retry.',
          );
        }
        return item.copyWith(
          state: OutboxState.queued,
          attempts: attempts,
          nextAttemptAt: _now().add(backoffFor(attempts)),
          message: failure.message,
        );
      case DataFailureCode.readOnly:
      case DataFailureCode.idempotencyReused:
      case DataFailureCode.balanceChanged:
      case DataFailureCode.notFound:
      case DataFailureCode.validation:
      case DataFailureCode.conflict:
        return item.copyWith(
          state: OutboxState.needsReview,
          clearNextAttempt: true,
          message: failure.message,
        );
    }
  }

  Future<void> _send(OutboxItem item) {
    switch (item.kind) {
      case OutboxKind.post:
        return transactions.post(
          operationId: item.id,
          accountId: item.accountId,
          amount: item.amount,
          type: item.type!,
          date: item.date,
          description: item.description,
          categoryId: item.categoryId,
        );
      case OutboxKind.transfer:
        return transactions.transfer(
          operationId: item.id,
          fromAccountId: item.accountId,
          toAccountId: item.toAccountId!,
          amount: Money(item.amount.amount),
          date: item.date,
          description: item.description,
        );
    }
  }

  OutboxItem? _find(String id) {
    for (final i in _items) {
      if (i.id == id) return i;
    }
    return null;
  }

  void _replace(OutboxItem updated) {
    _items = [for (final i in _items) i.id == updated.id ? updated : i];
  }

  /// Puts an entry back in the queue for an immediate manual retry.
  Future<void> retry(String id) async {
    final item = _find(id);
    if (item == null || item.state == OutboxState.syncing) return;
    _replace(
      item.copyWith(
        state: OutboxState.queued,
        attempts: 0,
        clearNextAttempt: true,
        clearMessage: true,
      ),
    );
    await _persist();
    onChanged?.call();
  }

  /// Retries every entry that gave up or was refused.
  Future<void> retryAllStuck() async {
    var changed = false;
    for (final i in List.of(_items)) {
      if (i.state == OutboxState.failed || i.state == OutboxState.needsReview) {
        _replace(
          i.copyWith(
            state: OutboxState.queued,
            attempts: 0,
            clearNextAttempt: true,
            clearMessage: true,
          ),
        );
        changed = true;
      }
    }
    if (changed) {
      await _persist();
      onChanged?.call();
    }
  }

  /// Deletes an entry that was never sent. This is the only way an entry leaves the queue without being sent.
  Future<void> discard(String id) async {
    final item = _find(id);
    if (item == null || item.state == OutboxState.syncing) return;
    _items = [
      for (final i in _items)
        if (i.id != id) i,
    ];
    try {
      await _persist();
    } catch (_) {
      _items = [..._items, item]
        ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
      onChanged?.call();
      rethrow;
    }
    onChanged?.call();
  }

  /// Forgets everything on this phone (sign-out). Does not send anything.
  Future<void> clear() async {
    _items = [];
    _recovered = false;
    await _writeChain; // let any write in flight finish first, so it cannot recreate the file afterwards
    await store.clear();
    onChanged?.call();
  }

  Future<void> _writeChain = Future<void>.value();

  /// Writes the current entries to disk. Writes are strictly one after another and each writes the state as it
  /// is when its turn comes, so an older snapshot can never overwrite a newer one.
  Future<void> _persist() {
    final run = _writeChain.then((_) => store.save(_items));
    _writeChain = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  Future<void> _persistQuietly() async {
    try {
      await _persist();
    } catch (_) {
      // See the comment where the entry is removed after a successful send.
    }
  }
}
