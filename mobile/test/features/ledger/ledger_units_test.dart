import 'dart:io';

import 'package:finpilot/app/router_redirect.dart';
import 'package:finpilot/core/errors/data_failure.dart';
import 'package:finpilot/features/accounts/domain/account.dart';
import 'package:finpilot/features/transactions/data/supabase_transactions_repository.dart';
import 'package:finpilot/features/transactions/domain/ledger.dart';
import 'package:finpilot/shared/money/money.dart';
import 'package:finpilot/shared/validation/validators.dart';
import 'package:finpilot/shared/widgets/amount_text.dart';
import 'package:finpilot/shared/widgets/entry_date.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

void main() {
  group('LedgerEntry.fromRow', () {
    Map<String, dynamic> row({
      Object? amount = 5000,
      Object? signed = -5000,
      Object? type = 'expense',
    }) => {
      'id': 'tx-1',
      'account_id': 'acc-1',
      'transaction_type': type,
      'amount': amount,
      'signed_amount': signed,
      'transaction_date': '2026-11-30T10:15:30.123456+00:00',
      'is_reversed': true,
      'description': 'Lunch',
      'category_id': 'cat-1',
      'reversal_of_id': null,
      'transfer_id': null,
      'counterpart_account_id': null,
    };

    test('reads every field', () {
      final e = LedgerEntry.fromRow(row());
      expect(e.id, 'tx-1');
      expect(e.type, TransactionType.expense);
      expect(e.amount, const Money(5000));
      expect(e.signedAmount, const Money(-5000));
      expect(e.isReversed, isTrue);
      expect(e.description, 'Lunch');
      expect(e.dateRaw, '2026-11-30T10:15:30.123456+00:00');
      expect(e.date.toUtc().microsecond, 456);
    });

    test(
      'accepts numbers as int, double or string (JSON from PostgREST varies)',
      () {
        expect(
          LedgerEntry.fromRow(row(amount: 5000.0, signed: -5000.0)).amount,
          const Money(5000),
        );
        expect(
          LedgerEntry.fromRow(
            row(amount: '5000', signed: '-5000'),
          ).signedAmount,
          const Money(-5000),
        );
      },
    );

    test('keeps amounts larger than 32 bits exact', () {
      final e = LedgerEntry.fromRow(
        row(amount: 9000000000000, signed: 9000000000000),
      );
      expect(e.amount.amount, 9000000000000);
    });

    test('an unknown type falls back safely instead of crashing', () {
      expect(
        LedgerEntry.fromRow(row(type: 'something_new')).type,
        TransactionType.expense,
      );
    });

    test('missing optional flags default to false/null', () {
      final r = row()
        ..remove('is_reversed')
        ..remove('description');
      final e = LedgerEntry.fromRow(r);
      expect(e.isReversed, isFalse);
      expect(e.description, isNull);
    });
  });

  group('reversibility', () {
    test('only ordinary entries can be reversed', () {
      for (final t in [
        TransactionType.income,
        TransactionType.expense,
        TransactionType.refund,
        TransactionType.fee,
        TransactionType.interest,
        TransactionType.reconciliationAdjustment,
      ]) {
        expect(t.isReversible, isTrue, reason: t.dbValue);
      }
      for (final t in [
        TransactionType.transferIn,
        TransactionType.transferOut,
        TransactionType.reversal,
      ]) {
        expect(t.isReversible, isFalse, reason: t.dbValue);
      }
    });

    test(
      'transfers are reversed as a whole: a leg offers the transfer reversal, not the entry one',
      () {
        LedgerEntry leg({
          String? transferId,
          bool reversed = false,
          TransactionType type = TransactionType.transferOut,
        }) => LedgerEntry(
          id: 'a',
          accountId: 'b',
          type: type,
          amount: const Money(1),
          signedAmount: const Money(-1),
          date: DateTime(2026),
          dateRaw: '2026-01-01T00:00:00+00:00',
          isReversed: reversed,
          transferId: transferId,
        );
        expect(leg(transferId: 't1').canReverse, isFalse);
        expect(leg(transferId: 't1').canReverseTransfer, isTrue);
        expect(
          leg(
            transferId: 't1',
            type: TransactionType.transferIn,
          ).canReverseTransfer,
          isTrue,
        );
        expect(
          leg(transferId: 't1', reversed: true).canReverseTransfer,
          isFalse,
        );
        expect(
          leg(transferId: null).canReverseTransfer,
          isFalse,
          reason: 'needs the transfer id',
        );
        expect(
          leg(
            transferId: 't1',
            type: TransactionType.expense,
          ).canReverseTransfer,
          isFalse,
        );
      },
    );

    test('a reversed entry cannot be reversed again', () {
      LedgerEntry make({required bool reversed}) => LedgerEntry(
        id: 'a',
        accountId: 'b',
        type: TransactionType.expense,
        amount: const Money(1),
        signedAmount: const Money(-1),
        date: DateTime(2026),
        dateRaw: '2026-01-01T00:00:00+00:00',
        isReversed: reversed,
      );
      expect(make(reversed: false).canReverse, isTrue);
      expect(make(reversed: true).canReverse, isFalse);
    });

    test('the user can record exactly five kinds by hand', () {
      expect(TransactionType.postable.map((t) => t.dbValue), [
        'income',
        'expense',
        'refund',
        'fee',
        'interest',
      ]);
    });

    test(
      'income and interest use income categories; the rest use expense categories',
      () {
        expect(TransactionType.income.usesIncomeCategories, isTrue);
        expect(TransactionType.interest.usesIncomeCategories, isTrue);
        for (final t in [
          TransactionType.expense,
          TransactionType.refund,
          TransactionType.fee,
        ]) {
          expect(t.usesIncomeCategories, isFalse, reason: t.dbValue);
        }
      },
    );
  });

  group('Account.fromRows', () {
    test('merges balance and details', () {
      final a = Account.fromRows(
        balance: {
          'account_id': 'a1',
          'name': 'MoMo',
          'current_balance': 1200,
          'opening_balance': '1000',
          'is_overdrawn': false,
        },
        details: {'account_type': 'mobile_money', 'provider': 'MTN'},
      );
      expect(a.type, AccountType.mobileMoney);
      expect(a.provider, 'MTN');
      expect(a.balance, const Money(1200));
      expect(a.openingBalance, const Money(1000));
    });

    test('keeps a negative balance and the overdrawn flag', () {
      final a = Account.fromRows(
        balance: {
          'account_id': 'a1',
          'name': 'Cash',
          'current_balance': -300,
          'opening_balance': 0,
          'is_overdrawn': true,
        },
        details: {'account_type': 'cash'},
      );
      expect(a.balance, const Money(-300));
      expect(a.isOverdrawn, isTrue);
    });

    test('an unknown account type becomes other', () {
      expect(AccountType.fromDb('crypto'), AccountType.other);
      expect(AccountType.fromDb(null), AccountType.other);
    });
  });

  group('paging cursor', () {
    test('the next cursor is the last entry shown', () {
      LedgerEntry e(String id, String raw) => LedgerEntry(
        id: id,
        accountId: 'a',
        type: TransactionType.income,
        amount: const Money(1),
        signedAmount: const Money(1),
        date: DateTime.parse(raw),
        dateRaw: raw,
        isReversed: false,
      );
      final page = LedgerPage(
        entries: [
          e('z', '2026-02-01T00:00:00+00:00'),
          e('y', '2026-01-01T00:00:00+00:00'),
        ],
        hasMore: true,
      );
      expect(page.nextCursor!.id, 'y');
      expect(page.nextCursor!.dateRaw, '2026-01-01T00:00:00+00:00');
      expect(const LedgerPage(entries: [], hasMore: false).nextCursor, isNull);
    });

    test(
      'the filter is strictly-after in (date desc, id desc) order, quoted, without a "+" to mangle',
      () {
        final filter = SupabaseTransactionsRepository.keysetFilter(
          const LedgerCursor(
            dateRaw: '2026-11-30T10:15:30.123456+00:00',
            id: 'abc-123',
          ),
        );
        expect(
          filter,
          'transaction_date.lt."2026-11-30T10:15:30.123456Z",and(transaction_date.eq."2026-11-30T10:15:30.123456Z",id.lt.abc-123)',
        );
        expect(filter, isNot(contains('+')));
      },
    );

    test('a non-UTC offset is converted, not dropped', () {
      final filter = SupabaseTransactionsRepository.keysetFilter(
        const LedgerCursor(dateRaw: '2026-11-30T12:00:00+02:00', id: 'x'),
      );
      expect(filter, contains('2026-11-30T10:00:00.000Z'));
    });
  });

  group('mapDataError', () {
    DataFailure fromServer(String message) =>
        mapDataError(sb.PostgrestException(message: message));

    test(
      'known database codes become plain language and never leak the raw message',
      () {
        final cases = {
          'ACCOUNT_DELETION_PENDING': DataFailureCode.readOnly,
          'ACCOUNT_ARCHIVED': DataFailureCode.conflict,
          'ACCOUNT_NOT_FOUND_OR_NOT_OWNED': DataFailureCode.notFound,
          'IDEMPOTENCY_KEY_REUSED': DataFailureCode.idempotencyReused,
          'TRANSACTION_ALREADY_REVERSED': DataFailureCode.conflict,
          'TRANSFER_ALREADY_REVERSED': DataFailureCode.conflict,
          'TRANSFER_NOT_FOUND': DataFailureCode.notFound,
          'INVALID_AMOUNT': DataFailureCode.validation,
          'INVALID_TRANSACTION_DATE': DataFailureCode.validation,
          'TRANSFER_ACCOUNTS_MUST_DIFFER': DataFailureCode.validation,
          'DUPLICATE_SOURCE_REFERENCE': DataFailureCode.conflict,
          'INPUT_TOO_LONG': DataFailureCode.validation,
        };
        cases.forEach((code, expected) {
          final failure = fromServer(code);
          expect(failure.code, expected, reason: code);
          expect(failure.message, isNot(contains(code)), reason: code);
          expect(
            failure.message,
            isNot(contains('_')),
            reason: '$code message should be plain language',
          );
        });
      },
    );

    test('a code inside a longer server message is still recognised', () {
      expect(
        fromServer('P0001: ACCOUNT_ARCHIVED (context ...)').code,
        DataFailureCode.conflict,
      );
    });

    test('unknown server errors are generic and hide the details', () {
      final f = fromServer('relation "secret_table" does not exist');
      expect(f.code, DataFailureCode.unknown);
      expect(f.message, isNot(contains('secret_table')));
    });

    test('connection problems map to network', () {
      expect(
        mapDataError(const SocketException('no route')).code,
        DataFailureCode.network,
      );
      expect(mapDataError(Exception('boom')).code, DataFailureCode.unknown);
    });

    test('a DataFailure passes through unchanged', () {
      const original = DataFailure(DataFailureCode.validation, 'x');
      expect(identical(mapDataError(original), original), isTrue);
    });
  });

  group('entryTimestamp', () {
    test('today keeps the current time', () {
      final now = DateTime(2026, 11, 30, 9, 41, 7);
      expect(entryTimestamp(DateTime(2026, 11, 30), now: now), now);
    });

    test(
      'a past day is recorded at midday so it stays on that calendar day',
      () {
        final now = DateTime(2026, 11, 30, 9, 41);
        expect(
          entryTimestamp(DateTime(2026, 11, 2), now: now),
          DateTime(2026, 11, 2, 12),
        );
      },
    );

    test('the earliest date offered matches the database limit', () {
      expect(kEarliestEntryDate, DateTime(2000));
    });
  });

  group('new validators', () {
    test('positiveAmount', () {
      expect(Validators.positiveAmount('5,000'), isNull);
      expect(Validators.positiveAmount('1'), isNull);
      expect(Validators.positiveAmount('0'), isNotNull);
      expect(Validators.positiveAmount('12.5'), isNotNull);
      expect(Validators.positiveAmount('-5'), isNotNull);
      expect(Validators.positiveAmount(''), isNotNull);
      expect(Validators.positiveAmount(null), isNotNull);
    });

    test('openingBalance allows blank and zero but not decimals', () {
      expect(Validators.openingBalance(''), isNull);
      expect(Validators.openingBalance(null), isNull);
      expect(Validators.openingBalance('0'), isNull);
      expect(Validators.openingBalance('250,000'), isNull);
      expect(Validators.openingBalance('1.5'), isNotNull);
      expect(Validators.openingBalance('abc'), isNotNull);
    });

    test('accountName, description, reason limits', () {
      expect(Validators.accountName(' '), isNotNull);
      expect(Validators.accountName('x' * 81), isNotNull);
      expect(Validators.accountName('x' * 80), isNull);
      expect(Validators.description(null), isNull);
      expect(Validators.description('x' * 500), isNull);
      expect(Validators.description('x' * 501), isNotNull);
      expect(Validators.reason('ab'), isNotNull);
      expect(Validators.reason('abc'), isNull);
      expect(Validators.reason('x' * 201), isNotNull);
    });
  });

  group('SignedAmountText.format', () {
    test('always carries a sign for non-zero amounts', () {
      expect(SignedAmountText.format(const Money(1500)), '+RWF 1,500');
      expect(SignedAmountText.format(const Money(-1500)), '-RWF 1,500');
    });
  });

  group('route builders', () {
    test('build the expected locations', () {
      expect(Routes.accountDetail('abc'), '/accounts/abc');
      expect(Routes.transactionNew(), '/transactions/new');
      expect(
        Routes.transactionNew(accountId: 'a b'),
        '/transactions/new?account=a+b',
      );
      expect(Routes.transferNew(), '/transfers/new');
      expect(Routes.transferNew(fromAccountId: 'x'), '/transfers/new?from=x');
    });

    test(
      'signed-out people cannot reach the ledger screens, signed-in ones can',
      () {
        for (final loc in [
          '/accounts/new',
          '/accounts/abc',
          '/transactions/new',
          '/transfers/new',
        ]) {
          expect(
            computeRedirect(
              session: SessionStatus.signedOut,
              onboardingCompleted: null,
              location: loc,
            ),
            Routes.login,
            reason: loc,
          );
          expect(
            computeRedirect(
              session: SessionStatus.signedIn,
              onboardingCompleted: true,
              location: loc,
            ),
            isNull,
            reason: loc,
          );
          expect(
            computeRedirect(
              session: SessionStatus.signedIn,
              onboardingCompleted: false,
              location: loc,
            ),
            Routes.onboarding,
            reason: loc,
          );
        }
      },
    );
  });
}
