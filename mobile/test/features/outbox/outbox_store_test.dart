import 'dart:convert';
import 'dart:io';

import 'package:finpilot/features/outbox/domain/outbox_item.dart';
import 'package:finpilot/features/outbox/domain/outbox_store.dart';
import 'package:finpilot/features/transactions/domain/ledger.dart';
import 'package:finpilot/shared/money/money.dart';
import 'package:flutter_test/flutter_test.dart';

OutboxItem sample({
  String id = '11111111-2222-3333-4444-555555555555',
  String description = 'Salary advance',
}) => OutboxItem.post(
  id: id,
  userId: 'user-1',
  accountId: 'acc-1',
  amount: const Money(12500),
  type: TransactionType.income,
  date: DateTime.utc(2026, 11, 30, 10),
  createdAt: DateTime.utc(2026, 12, 1, 9),
  description: description,
  categoryId: 'cat-1',
);

void main() {
  group('backoffFor', () {
    test('doubles from five seconds and is capped at fifteen minutes', () {
      expect(
        [for (var i = 1; i <= 8; i++) backoffFor(i).inSeconds],
        [5, 10, 20, 40, 80, 160, 320, 640],
      );
      expect(backoffFor(9), const Duration(minutes: 15));
      expect(backoffFor(50), const Duration(minutes: 15));
      expect(backoffFor(1000), const Duration(minutes: 15));
    });

    test('tolerates zero and negative attempts', () {
      expect(backoffFor(0), const Duration(seconds: 5));
      expect(backoffFor(-3), const Duration(seconds: 5));
    });
  });

  group('OutboxItem', () {
    test('survives a JSON round trip with every field', () {
      final item = sample().copyWith(
        state: OutboxState.needsReview,
        attempts: 3,
        nextAttemptAt: DateTime.utc(2026, 12, 1, 11),
        message: 'That account is archived.',
      );
      final back = OutboxItem.fromJson(
        jsonDecode(jsonEncode(item.toJson())) as Map<String, dynamic>,
      );

      expect(back.id, item.id);
      expect(back.userId, 'user-1');
      expect(back.kind, OutboxKind.post);
      expect(back.accountId, 'acc-1');
      expect(back.amount, const Money(12500));
      expect(back.type, TransactionType.income);
      expect(back.description, 'Salary advance');
      expect(back.categoryId, 'cat-1');
      expect(back.date, DateTime.utc(2026, 11, 30, 10));
      expect(back.createdAt, DateTime.utc(2026, 12, 1, 9));
      expect(back.state, OutboxState.needsReview);
      expect(back.attempts, 3);
      expect(back.nextAttemptAt, DateTime.utc(2026, 12, 1, 11));
      expect(back.message, 'That account is archived.');
    });

    test('a transfer keeps both accounts', () {
      final t = OutboxItem.transfer(
        id: 't',
        userId: 'u',
        fromAccountId: 'a',
        toAccountId: 'b',
        amount: const Money(5),
        date: DateTime.utc(2026, 1, 1),
        createdAt: DateTime.utc(2026, 1, 2),
      );
      final back = OutboxItem.fromJson(
        jsonDecode(jsonEncode(t.toJson())) as Map<String, dynamic>,
      );
      expect(back.kind, OutboxKind.transfer);
      expect(back.accountId, 'a');
      expect(back.toAccountId, 'b');
      expect(back.type, isNull);
    });

    test('"syncing" is never written to disk', () {
      expect(
        sample().copyWith(state: OutboxState.syncing).toJson()['state'],
        'queued',
      );
    });

    test('timestamps are kept in UTC even if given in local time', () {
      final local = DateTime(2026, 12, 1, 9);
      final item = OutboxItem.post(
        id: 'x',
        userId: 'u',
        accountId: 'a',
        amount: const Money(1),
        type: TransactionType.expense,
        date: local,
        createdAt: local,
      );
      expect(item.date.isUtc, isTrue);
      expect(item.createdAt.isUtc, isTrue);
    });

    test(
      'invalid data is rejected with a FormatException, not a crash or a half-built entry',
      () {
        for (final bad in <Map<String, dynamic>>[
          {},
          {...sample().toJson(), 'kind': 'bogus'},
          {...sample().toJson(), 'state': 'bogus'},
          {...sample().toJson(), 'amount': 'lots'},
          {...sample().toJson(), 'date': 'not a date'},
          {...sample().toJson(), 'id': null},
        ]) {
          expect(
            () => OutboxItem.fromJson(bad),
            throwsFormatException,
            reason: '$bad',
          );
        }
      },
    );

    test('copyWith can clear the retry time and the message', () {
      final item = sample().copyWith(
        nextAttemptAt: DateTime.utc(2026, 1, 1),
        message: 'x',
      );
      final cleared = item.copyWith(clearNextAttempt: true, clearMessage: true);
      expect(cleared.nextAttemptAt, isNull);
      expect(cleared.message, isNull);
      expect(
        item.copyWith(state: OutboxState.failed).nextAttemptAt,
        DateTime.utc(2026, 1, 1),
        reason: 'otherwise kept',
      );
    });

    test(
      'the display effect follows the entry type and, for transfers, the side',
      () {
        OutboxItem p(TransactionType t) => OutboxItem.post(
          id: 'x',
          userId: 'u',
          accountId: 'a',
          amount: const Money(100),
          type: t,
          date: DateTime.utc(2026),
          createdAt: DateTime.utc(2026),
        );
        expect(p(TransactionType.income).displayEffectOn('a').amount, 100);
        expect(p(TransactionType.refund).displayEffectOn('a').amount, 100);
        expect(p(TransactionType.interest).displayEffectOn('a').amount, 100);
        expect(p(TransactionType.expense).displayEffectOn('a').amount, -100);
        expect(p(TransactionType.fee).displayEffectOn('a').amount, -100);
        final t = OutboxItem.transfer(
          id: 't',
          userId: 'u',
          fromAccountId: 'a',
          toAccountId: 'b',
          amount: const Money(100),
          date: DateTime.utc(2026),
          createdAt: DateTime.utc(2026),
        );
        expect(t.displayEffectOn('a').amount, -100);
        expect(t.displayEffectOn('b').amount, 100);
        expect(t.involves('a'), isTrue);
        expect(t.involves('b'), isTrue);
        expect(t.involves('c'), isFalse);
      },
    );
  });

  group('EncryptedFileOutboxStore', () {
    late Directory dir;
    late InMemoryOutboxKeyStore keys;
    late EncryptedFileOutboxStore store;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('finpilot_outbox_test_');
      keys = InMemoryOutboxKeyStore();
      store = EncryptedFileOutboxStore(
        directory: dir,
        keys: keys,
        now: () => DateTime.utc(2026, 12, 1, 12),
      );
    });

    tearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    File file() => File('${dir.path}${Platform.pathSeparator}outbox.v1.enc');
    List<String> names() =>
        dir
            .listSync()
            .map((e) => e.path.split(Platform.pathSeparator).last)
            .toList()
          ..sort();

    test(
      'a new install has nothing saved, and that is not reported as damage',
      () async {
        final load = await store.load();
        expect(load.items, isEmpty);
        expect(load.recovered, isFalse);
      },
    );

    test('saved entries come back intact', () async {
      await store.save([sample(), sample(id: 'second', description: 'Taxi')]);
      final load = await store.load();
      expect(load.recovered, isFalse);
      expect(load.items.map((i) => i.id), [
        '11111111-2222-3333-4444-555555555555',
        'second',
      ]);
      expect(load.items.last.description, 'Taxi');
      expect(load.items.first.amount, const Money(12500));
    });

    test(
      'the file does not contain readable amounts, descriptions or ids',
      () async {
        await store.save([sample(description: 'Secret medical bill')]);
        final bytes = await file().readAsBytes();
        final asText = latin1.decode(bytes);
        for (final needle in [
          'Secret medical bill',
          'acc-1',
          'user-1',
          '12500',
          '11111111-2222',
          'amount',
          'userId',
        ]) {
          expect(
            asText.contains(needle),
            isFalse,
            reason: 'found "$needle" in the saved file',
          );
        }
      },
    );

    test(
      'a key is made on first save, kept in the key store (not beside the file) and reused',
      () async {
        expect(await keys.read(), isNull);
        await store.save([sample()]);
        final first = await keys.read();
        expect(first, isNotNull);
        expect(first, hasLength(32), reason: 'a 256-bit key');
        await store.save([sample(), sample(id: 'two')]);
        expect(await keys.read(), first);
        expect(names(), [
          'outbox.v1.enc',
        ], reason: 'no key file next to the data');
      },
    );

    test(
      'every save uses a fresh nonce, so identical contents encrypt differently',
      () async {
        await store.save([sample()]);
        final a = await file().readAsBytes();
        await store.save([sample()]);
        final b = await file().readAsBytes();
        expect(a, isNot(b));
      },
    );

    test(
      'saving twice replaces the file and leaves no temporary file behind',
      () async {
        await store.save([sample()]);
        await store.save([sample(id: 'only-this')]);
        expect(names(), ['outbox.v1.enc']);
        expect((await store.load()).items.single.id, 'only-this');
      },
    );

    test('saving an empty list is valid', () async {
      await store.save([sample()]);
      await store.save([]);
      final load = await store.load();
      expect(load.items, isEmpty);
      expect(load.recovered, isFalse);
    });

    test(
      'a file encrypted with a different key is set aside, reported, and not deleted',
      () async {
        await store.save([sample()]);
        await keys.write(List<int>.filled(32, 7)); // the keystore was reset
        final load = await store.load();

        expect(load.items, isEmpty);
        expect(load.recovered, isTrue);
        expect(
          names().where((n) => n.startsWith('outbox.corrupt.')),
          hasLength(1),
          reason: 'kept for recovery',
        );
        expect(await file().exists(), isFalse);

        await store.save([sample(id: 'fresh')]);
        expect(
          (await store.load()).items.single.id,
          'fresh',
          reason: 'the queue works again afterwards',
        );
      },
    );

    test('a tampered file is detected rather than trusted', () async {
      await store.save([sample()]);
      final bytes = await file().readAsBytes();
      bytes[bytes.length ~/ 2] ^= 0xFF;
      await file().writeAsBytes(bytes);

      final load = await store.load();
      expect(load.items, isEmpty);
      expect(load.recovered, isTrue);
    });

    test('a truncated or empty file is reported, not crashed on', () async {
      await store.save([sample()]);
      final bytes = await file().readAsBytes();
      await file().writeAsBytes(bytes.sublist(0, 10));
      expect((await store.load()).recovered, isTrue);

      await store.save([sample()]);
      await file().writeAsBytes(<int>[]);
      expect((await store.load()).recovered, isTrue);
    });

    test('garbage that is not encrypted data is reported', () async {
      await store.save([sample()]);
      await file().writeAsString('{"v":1,"items":[]} plain text');
      expect((await store.load()).recovered, isTrue);
    });

    test('a file whose key has gone missing is reported', () async {
      await store.save([sample()]);
      await keys.delete();
      final load = await store.load();
      expect(load.recovered, isTrue);
      expect(load.items, isEmpty);
    });

    test('clearing removes the data and the key', () async {
      await store.save([sample()]);
      await store.clear();
      expect(await file().exists(), isFalse);
      expect(await keys.read(), isNull);
      expect((await store.load()).items, isEmpty);
    });

    test('clearing an already empty store is harmless', () async {
      await store.clear();
      await store.clear();
    });

    test('it creates its folder if it does not exist yet', () async {
      final nested = Directory(
        '${dir.path}${Platform.pathSeparator}a${Platform.pathSeparator}b',
      );
      final s = EncryptedFileOutboxStore(directory: nested, keys: keys);
      await s.save([sample()]);
      expect((await s.load()).items, hasLength(1));
    });
  });
}
