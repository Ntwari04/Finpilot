import 'dart:io';

import 'package:finpilot/core/errors/data_failure.dart';
import 'package:finpilot/features/outbox/domain/outbox_engine.dart';
import 'package:finpilot/features/outbox/domain/outbox_item.dart';
import 'package:finpilot/features/outbox/domain/outbox_store.dart';
import 'package:finpilot/features/transactions/domain/ledger.dart';
import 'package:finpilot/features/transactions/domain/transactions_repository.dart';
import 'package:finpilot/shared/money/money.dart';
import 'package:flutter_test/flutter_test.dart';

const _network = DataFailure(
  DataFailureCode.network,
  'Cannot reach FinPilot. Check your connection and try again.',
);

/// A pretend server that remembers the operation ids it has accepted, like the real one does, so a repeated
/// request is answered with success and changes nothing.
class FakeServer implements TransactionsRepository {
  final List<Object?> script = [];
  final Set<String> accepted = {};
  final List<String> attempts = [];
  final List<String> kinds = [];
  int postings = 0;

  /// Outcomes for the next calls, in order. null = accept. A [DataFailure] (or any object) = fail.
  /// `'apply-then-lose-reply'` = the server accepts it but the reply never arrives.
  void willDo(List<Object?> outcomes) => script.addAll(outcomes);

  Future<void> _handle(String operationId, String kind) async {
    attempts.add(operationId);
    kinds.add(kind);
    final outcome = script.isEmpty ? null : script.removeAt(0);
    if (outcome == 'apply-then-lose-reply') {
      _apply(operationId);
      throw _network;
    }
    if (outcome != null) throw outcome;
    _apply(operationId);
  }

  void _apply(String operationId) {
    if (accepted.add(operationId)) postings++;
  }

  @override
  Future<void> post({
    required String operationId,
    required String accountId,
    required Money amount,
    required TransactionType type,
    required DateTime date,
    String? description,
    String? categoryId,
  }) => _handle(operationId, 'post');

  @override
  Future<void> transfer({
    required String operationId,
    required String fromAccountId,
    required String toAccountId,
    required Money amount,
    required DateTime date,
    String? description,
  }) => _handle(operationId, 'transfer');

  @override
  Future<LedgerPage> page({
    String? accountId,
    LedgerCursor? after,
    int limit = 30,
  }) => throw UnimplementedError();

  @override
  Future<void> reverse({
    required String operationId,
    required String transactionId,
    required String reason,
  }) => throw UnimplementedError();

  @override
  Future<void> reverseTransfer({
    required String operationId,
    required String transferId,
    required String reason,
  }) => throw UnimplementedError();

  @override
  Future<void> setCategory({
    required String transactionId,
    String? categoryId,
  }) => throw UnimplementedError();

  @override
  Future<List<Category>> categories() => throw UnimplementedError();
}

class Clock {
  DateTime now = DateTime.utc(2026, 12, 1, 10);
  void advance(Duration d) => now = now.add(d);
}

OutboxItem post(
  String id, {
  String user = 'u1',
  int amount = 100,
  DateTime? created,
  String account = 'a1',
}) => OutboxItem.post(
  id: id,
  userId: user,
  accountId: account,
  amount: Money(amount),
  type: TransactionType.expense,
  date: DateTime.utc(2026, 11, 30),
  createdAt: created ?? DateTime.utc(2026, 12, 1, 9),
  description: 'item $id',
);

OutboxItem transfer(String id, {DateTime? created}) => OutboxItem.transfer(
  id: id,
  userId: 'u1',
  fromAccountId: 'a1',
  toAccountId: 'a2',
  amount: const Money(500),
  date: DateTime.utc(2026, 11, 30),
  createdAt: created ?? DateTime.utc(2026, 12, 1, 9),
);

({
  OutboxEngine engine,
  FakeServer server,
  InMemoryOutboxStore store,
  Clock clock,
})
setup({int maxAttempts = 8}) {
  final server = FakeServer();
  final store = InMemoryOutboxStore();
  final clock = Clock();
  final engine = OutboxEngine(
    store: store,
    transactions: server,
    now: () => clock.now,
    maxAttempts: maxAttempts,
  );
  return (engine: engine, server: server, store: store, clock: clock);
}

void main() {
  group('queueing', () {
    test(
      'an entry is saved to disk before it is accepted, in the order it was created',
      () async {
        final s = setup();
        await s.engine.load('u1');
        await s.engine.enqueue(
          post('b', created: DateTime.utc(2026, 12, 1, 9, 5)),
        );
        await s.engine.enqueue(
          post('a', created: DateTime.utc(2026, 12, 1, 9, 1)),
        );

        expect(s.engine.items.map((i) => i.id), ['a', 'b']);
        expect(
          s.store.saved.map((i) => i.id),
          ['a', 'b'],
          reason: 'what is on screen is what is on disk',
        );
      },
    );

    test('queueing the same entry twice keeps one', () async {
      final s = setup();
      await s.engine.load('u1');
      expect(await s.engine.enqueue(post('x')), isTrue);
      expect(await s.engine.enqueue(post('x')), isFalse);
      expect(s.engine.items, hasLength(1));
    });

    test(
      'if the entry cannot be saved to disk it is not queued, and the caller hears about it',
      () async {
        final s = setup();
        await s.engine.load('u1');
        s.store.failSave = true;

        await expectLater(
          s.engine.enqueue(post('x')),
          throwsA(isA<FileSystemException>()),
        );
        expect(s.engine.items, isEmpty);
      },
    );
  });

  group('sending', () {
    test(
      'sends in order, removes each entry only after the server accepted it, and saves as it goes',
      () async {
        final s = setup();
        await s.engine.load('u1');
        await s.engine.enqueue(
          post('1', created: DateTime.utc(2026, 12, 1, 9, 1)),
        );
        await s.engine.enqueue(
          transfer('2', created: DateTime.utc(2026, 12, 1, 9, 2)),
        );
        await s.engine.enqueue(
          post('3', created: DateTime.utc(2026, 12, 1, 9, 3)),
        );

        final r = await s.engine.sync();

        expect(r.sent, 3);
        expect(r.offline, isFalse);
        expect(s.server.attempts, ['1', '2', '3']);
        expect(s.server.kinds, ['post', 'transfer', 'post']);
        expect(s.engine.items, isEmpty);
        expect(s.store.saved, isEmpty);
      },
    );

    test(
      'a connection problem keeps the entry, schedules the retry, and stops the pass',
      () async {
        final s = setup();
        await s.engine.load('u1');
        await s.engine.enqueue(
          post('1', created: DateTime.utc(2026, 12, 1, 9, 1)),
        );
        await s.engine.enqueue(
          post('2', created: DateTime.utc(2026, 12, 1, 9, 2)),
        );
        s.server.willDo([_network]);

        final r = await s.engine.sync();

        expect(r.offline, isTrue);
        expect(r.sent, 0);
        expect(
          s.server.attempts,
          ['1'],
          reason: 'the second entry is not tried while the connection is down',
        );
        final first = s.engine.items.first;
        expect(first.state, OutboxState.queued);
        expect(first.attempts, 1);
        expect(
          first.nextAttemptAt,
          s.clock.now.add(const Duration(seconds: 5)),
        );
        expect(first.message, contains('Cannot reach FinPilot'));
        expect(
          s.store.saved.first.attempts,
          1,
          reason: 'the retry state survives a restart',
        );
      },
    );

    test(
      'an entry waits for its backoff, then is sent; "send now" skips the wait',
      () async {
        final s = setup();
        await s.engine.load('u1');
        await s.engine.enqueue(post('1'));
        s.server.willDo([_network]);
        await s.engine.sync();
        expect(s.engine.hasDueWork, isFalse);

        expect((await s.engine.sync()).sent, 0, reason: 'too early');
        expect(s.server.attempts, ['1']);

        s.clock.advance(const Duration(seconds: 5));
        expect(s.engine.hasDueWork, isTrue);
        expect((await s.engine.sync()).sent, 1);
        expect(s.engine.items, isEmpty);

        await s.engine.enqueue(post('2'));
        s.server.willDo([_network]);
        await s.engine.sync();
        expect((await s.engine.sync(force: true)).sent, 1, reason: 'forced');
      },
    );

    test(
      'the backoff doubles each time, then the entry gives up after the limit and waits for the person',
      () async {
        final s = setup(maxAttempts: 4);
        await s.engine.load('u1');
        await s.engine.enqueue(post('1'));
        s.server.willDo([_network, _network, _network, _network]);

        final waits = <Duration>[];
        for (var i = 0; i < 4; i++) {
          await s.engine.sync(force: true);
          final item = s.engine.items.single;
          if (item.nextAttemptAt != null) {
            waits.add(item.nextAttemptAt!.difference(s.clock.now));
          }
        }

        expect(waits, [
          const Duration(seconds: 5),
          const Duration(seconds: 10),
          const Duration(seconds: 20),
        ]);
        final stuck = s.engine.items.single;
        expect(stuck.state, OutboxState.failed);
        expect(stuck.attempts, 4);
        expect(stuck.nextAttemptAt, isNull);
        expect(stuck.message, contains('4 tries'));

        s.clock.advance(const Duration(days: 1));
        expect(
          (await s.engine.sync()).sent,
          0,
          reason: 'a failed entry is never retried automatically',
        );
        expect(
          (await s.engine.sync(force: true)).sent,
          0,
          reason: 'nor by "send now"; only an explicit retry',
        );
        expect(s.server.attempts, hasLength(4));

        await s.engine.retry('1');
        expect(s.engine.items.single.state, OutboxState.queued);
        expect(s.engine.items.single.attempts, 0);
        expect((await s.engine.sync()).sent, 1);
        expect(s.engine.items, isEmpty);
      },
    );

    test(
      'an unexpected error is retried with backoff like a connection problem, but does not stop the pass',
      () async {
        final s = setup();
        await s.engine.load('u1');
        await s.engine.enqueue(
          post('1', created: DateTime.utc(2026, 12, 1, 9, 1)),
        );
        await s.engine.enqueue(
          post('2', created: DateTime.utc(2026, 12, 1, 9, 2)),
        );
        s.server.willDo([StateError('server hiccup')]);

        final r = await s.engine.sync();

        expect(r.offline, isFalse);
        expect(r.sent, 1, reason: 'the second entry still goes');
        expect(s.engine.items.single.id, '1');
        expect(s.engine.items.single.state, OutboxState.queued);
        expect(s.engine.items.single.attempts, 1);
      },
    );
  });

  group('when the server refuses an entry', () {
    for (final code in [
      DataFailureCode.validation,
      DataFailureCode.conflict,
      DataFailureCode.notFound,
      DataFailureCode.readOnly,
      DataFailureCode.idempotencyReused,
    ]) {
      test(
        '$code needs review, is not retried, and does not block the entries after it',
        () async {
          final s = setup();
          await s.engine.load('u1');
          await s.engine.enqueue(
            post('bad', created: DateTime.utc(2026, 12, 1, 9, 1)),
          );
          await s.engine.enqueue(
            post('good', created: DateTime.utc(2026, 12, 1, 9, 2)),
          );
          s.server.willDo([DataFailure(code, 'That account is archived.')]);

          final r = await s.engine.sync();

          expect(r.needsReview, 1);
          expect(r.sent, 1);
          final bad = s.engine.items.single;
          expect(bad.id, 'bad');
          expect(bad.state, OutboxState.needsReview);
          expect(bad.message, 'That account is archived.');
          expect(bad.nextAttemptAt, isNull);

          s.clock.advance(const Duration(days: 1));
          await s.engine.sync(force: true);
          expect(
            s.server.attempts.where((a) => a == 'bad'),
            hasLength(1),
            reason: 'never retried on its own',
          );
          expect(
            s.store.saved.single.state,
            OutboxState.needsReview,
            reason: 'and it is still on disk, not lost',
          );
        },
      );
    }

    test(
      'a refused entry can be retried by the person, or discarded',
      () async {
        final s = setup();
        await s.engine.load('u1');
        await s.engine.enqueue(post('1'));
        s.server.willDo([
          const DataFailure(DataFailureCode.readOnly, 'read-only'),
        ]);
        await s.engine.sync();
        expect(s.engine.items.single.state, OutboxState.needsReview);

        await s.engine.retry('1');
        expect((await s.engine.sync()).sent, 1);

        await s.engine.enqueue(post('2'));
        s.server.willDo([const DataFailure(DataFailureCode.validation, 'bad')]);
        await s.engine.sync();
        await s.engine.discard('2');
        expect(s.engine.items, isEmpty);
        expect(s.store.saved, isEmpty);
      },
    );

    test(
      '"retry all" re-queues everything that gave up or was refused',
      () async {
        final s = setup(maxAttempts: 1);
        await s.engine.load('u1');
        await s.engine.enqueue(
          post('a', created: DateTime.utc(2026, 12, 1, 9, 1)),
        );
        await s.engine.enqueue(
          post('b', created: DateTime.utc(2026, 12, 1, 9, 2)),
        );
        s.server.willDo([_network]);
        await s.engine.sync();
        s.server.willDo([const DataFailure(DataFailureCode.validation, 'bad')]);
        await s.engine.sync(force: true);
        expect(s.engine.items.map((i) => i.state), [
          OutboxState.failed,
          OutboxState.needsReview,
        ]);

        await s.engine.retryAllStuck();
        expect(s.engine.items.map((i) => i.state), [
          OutboxState.queued,
          OutboxState.queued,
        ]);
        expect((await s.engine.sync()).sent, 2);
      },
    );
  });

  group('never posting twice, never losing an entry', () {
    test(
      'a request the server accepted but whose reply was lost is repeated safely with the same id',
      () async {
        final s = setup();
        await s.engine.load('u1');
        await s.engine.enqueue(post('1'));
        s.server.willDo(['apply-then-lose-reply']);

        await s.engine.sync();
        expect(s.server.postings, 1, reason: 'the server did record it');
        expect(
          s.engine.items,
          hasLength(1),
          reason: 'the phone cannot know, so it keeps the entry',
        );

        s.clock.advance(const Duration(seconds: 5));
        await s.engine.sync();

        expect(s.server.attempts, [
          '1',
          '1',
        ], reason: 'the same operation id both times');
        expect(s.server.postings, 1, reason: 'recorded exactly once');
        expect(s.engine.items, isEmpty);
      },
    );

    test(
      'after an app restart the saved entry is sent with its original id',
      () async {
        final s = setup();
        await s.engine.load('u1');
        await s.engine.enqueue(post('persisted-id'));
        s.server.willDo([_network]);
        await s.engine.sync();

        // The app is closed and reopened: a brand-new engine reads the same storage.
        final reopened = OutboxEngine(
          store: s.store,
          transactions: s.server,
          now: () => s.clock.now,
        );
        await reopened.load('u1');
        expect(reopened.items.single.id, 'persisted-id');
        expect(reopened.items.single.attempts, 1);

        s.clock.advance(const Duration(minutes: 1));
        await reopened.sync();
        expect(s.server.attempts, ['persisted-id', 'persisted-id']);
        expect(s.server.postings, 1);
        expect(reopened.items, isEmpty);
      },
    );

    test(
      'if saving fails right after a successful send, the entry is repeated after a restart and still posts once',
      () async {
        final s = setup();
        await s.engine.load('u1');
        await s.engine.enqueue(post('1'));
        s.store.failSave = true;

        final r = await s.engine.sync();
        expect(r.sent, 1);
        expect(s.engine.items, isEmpty, reason: 'in memory it is gone');
        expect(
          s.store.saved.single.id,
          '1',
          reason: 'but the disk still has it, because the save failed',
        );

        s.store.failSave = false;
        final reopened = OutboxEngine(
          store: s.store,
          transactions: s.server,
          now: () => s.clock.now,
        );
        await reopened.load('u1');
        expect(reopened.items, hasLength(1));
        await reopened.sync();

        expect(
          s.server.postings,
          1,
          reason: 'the repeat was recognised, not posted again',
        );
        expect(reopened.items, isEmpty);
        expect(s.store.saved, isEmpty);
      },
    );

    test(
      'an entry that was mid-send when the app stopped comes back as queued',
      () async {
        final store = InMemoryOutboxStore([
          post('1').copyWith(state: OutboxState.syncing),
        ]);
        final server = FakeServer();
        final engine = OutboxEngine(store: store, transactions: server);
        await engine.load('u1');
        expect(engine.items.single.state, OutboxState.queued);
        expect((await engine.sync()).sent, 1);
      },
    );

    test('two passes started at once send each entry once', () async {
      final s = setup();
      await s.engine.load('u1');
      await s.engine.enqueue(post('1'));
      await s.engine.enqueue(post('2'));

      final results = await Future.wait([
        s.engine.sync(),
        s.engine.sync(),
        s.engine.sync(force: true),
      ]);

      expect(results.where((r) => r.busy), hasLength(2));
      expect(results.fold<int>(0, (sum, r) => sum + r.sent), 2);
      expect(s.server.attempts, ['1', '2']);
      expect(s.server.postings, 2);
    });

    test(
      'entries added while a pass is running are picked up by the next pass',
      () async {
        final s = setup();
        await s.engine.load('u1');
        await s.engine.enqueue(post('1'));
        final running = s.engine.sync();
        await s.engine.enqueue(
          post('2', created: DateTime.utc(2026, 12, 1, 9, 30)),
        );
        await running;
        await s.engine.sync();
        expect(s.server.attempts, ['1', '2']);
        expect(s.engine.items, isEmpty);
      },
    );
  });

  group('whose entries', () {
    test(
      'entries saved by another user are never shown or sent, and are removed from the phone',
      () async {
        final s = setup();
        s.store.save([post('mine'), post('theirs', user: 'u2')]);
        await s.engine.load('u1');

        expect(s.engine.items.map((i) => i.id), ['mine']);
        expect(
          s.store.saved.map((i) => i.id),
          ['mine'],
          reason: 'the other user\'s entry is purged, not just hidden',
        );
        await s.engine.sync();
        expect(s.server.attempts, ['mine']);
      },
    );

    test('loading sorts entries into the order they were created', () async {
      final s = setup();
      s.store.save([
        post('late', created: DateTime.utc(2026, 12, 1, 9, 9)),
        post('early', created: DateTime.utc(2026, 12, 1, 9, 1)),
      ]);
      await s.engine.load('u1');
      expect(s.engine.items.map((i) => i.id), ['early', 'late']);
    });

    test(
      'clearing forgets everything on the phone without sending anything',
      () async {
        final s = setup();
        await s.engine.load('u1');
        await s.engine.enqueue(post('1'));
        await s.engine.clear();
        expect(s.engine.items, isEmpty);
        expect(s.store.saved, isEmpty);
        expect(s.server.attempts, isEmpty);
      },
    );
  });

  group('recovering from damaged storage', () {
    test('the engine reports it until acknowledged', () async {
      final s = setup();
      s.store.recoveredNext = true;
      await s.engine.load('u1');
      expect(s.engine.recoveredFromCorruption, isTrue);
      s.engine.acknowledgeRecovery();
      expect(s.engine.recoveredFromCorruption, isFalse);
    });
  });

  group('timing', () {
    test(
      'nextWakeUp is the earliest scheduled retry, and "now" for an entry that has not been tried',
      () async {
        final s = setup();
        await s.engine.load('u1');
        expect(s.engine.nextWakeUp, isNull);

        await s.engine.enqueue(
          post('1', created: DateTime.utc(2026, 12, 1, 9, 1)),
        );
        expect(s.engine.nextWakeUp, s.clock.now);

        s.server.willDo([_network]);
        await s.engine.sync();
        expect(
          s.engine.nextWakeUp,
          s.clock.now.add(const Duration(seconds: 5)),
        );
      },
    );

    test('a refused or failed entry does not keep waking the engine', () async {
      final s = setup();
      await s.engine.load('u1');
      await s.engine.enqueue(post('1'));
      s.server.willDo([const DataFailure(DataFailureCode.validation, 'bad')]);
      await s.engine.sync();
      expect(s.engine.nextWakeUp, isNull);
      expect(s.engine.hasDueWork, isFalse);
    });
  });
}
