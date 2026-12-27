// Integration test: the real Supabase repositories against a running local Supabase stack.
//
// Skipped unless both values are supplied, so `flutter test` stays hermetic:
//   flutter test test/integration --dart-define=SUPABASE_URL=http://127.0.0.1:54321 \
//                                  --dart-define=SUPABASE_ANON_KEY=<publishable key>
//
// Each run signs up fresh users with unique emails; nothing is deleted afterwards (local database only).
@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:finpilot/core/errors/data_failure.dart';
import 'package:finpilot/features/accounts/data/supabase_accounts_repository.dart';
import 'package:finpilot/features/accounts/domain/account.dart';
import 'package:finpilot/features/ai/data/supabase_ai_repository.dart';
import 'package:finpilot/features/detections/data/supabase_detections_repository.dart';
import 'package:finpilot/features/detections/domain/detected_transaction.dart';
import 'package:finpilot/features/ai/domain/ai_suggestion.dart';
import 'package:finpilot/features/ai/domain/weekly_review.dart';
import 'package:finpilot/features/auth/data/supabase_auth_repository.dart';
import 'package:finpilot/features/auth/domain/auth_repository.dart';
import 'package:finpilot/features/bills/data/supabase_recurring_repository.dart';
import 'package:finpilot/features/bills/domain/recurring.dart';
import 'package:finpilot/features/debts/data/supabase_debts_repository.dart';
import 'package:finpilot/features/debts/domain/debt.dart';
import 'package:finpilot/features/goals/data/supabase_goals_repository.dart';
import 'package:finpilot/features/notifications/data/supabase_notifications_repository.dart';
import 'package:finpilot/features/notifications/domain/app_notification.dart';
import 'package:finpilot/features/goals/domain/savings_goal.dart';
import 'package:finpilot/features/budgets/data/supabase_budget_repository.dart';
import 'package:finpilot/features/budgets/domain/budget.dart';
import 'package:finpilot/features/imports/data/supabase_import_repository.dart';
import 'package:finpilot/features/imports/domain/csv_import.dart';
import 'package:finpilot/features/imports/domain/import_models.dart';
import 'package:finpilot/features/outbox/domain/outbox_engine.dart';
import 'package:finpilot/features/outbox/domain/outbox_item.dart';
import 'package:finpilot/features/outbox/domain/outbox_store.dart';
import 'package:finpilot/features/profile/data/supabase_profile_repository.dart';
import 'package:finpilot/features/push/data/supabase_push_repository.dart';
import 'package:finpilot/features/profile/domain/profile_repository.dart';
import 'package:finpilot/features/reconciliation/data/supabase_reconciliation_repository.dart';
import 'package:finpilot/features/reconciliation/domain/reconciliation.dart';
import 'package:finpilot/features/reports/data/supabase_reports_repository.dart';
import 'package:finpilot/features/reports/domain/report.dart';
import 'package:finpilot/features/transactions/data/supabase_transactions_repository.dart';
import 'package:finpilot/features/transactions/domain/ledger.dart';
import 'package:finpilot/features/transactions/domain/transactions_repository.dart';
import 'package:finpilot/shared/money/money.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

const _url = String.fromEnvironment('SUPABASE_URL');
const _key = String.fromEnvironment('SUPABASE_ANON_KEY');
final _enabled = _url.isNotEmpty && _key.isNotEmpty;

const _password = 'correct horse battery';
const _uuid = Uuid();

class _Session {
  _Session(String label) {
    email = 'it-$label-${DateTime.now().microsecondsSinceEpoch}@example.test';
    client = SupabaseClient(
      _url,
      _key,
      // The implicit flow needs no storage object; the app itself uses supabase_flutter, which provides one.
      authOptions: const AuthClientOptions(
        autoRefreshToken: false,
        authFlowType: AuthFlowType.implicit,
      ),
    );
    auth = SupabaseAuthRepository(client);
    profile = SupabaseProfileRepository(client);
    accounts = SupabaseAccountsRepository(client);
    tx = SupabaseTransactionsRepository(client);
    recon = SupabaseReconciliationRepository(client);
    imports = SupabaseImportRepository(client);
    budgets = SupabaseBudgetRepository(client);
    recurring = SupabaseRecurringRepository(client);
    goals = SupabaseGoalsRepository(client);
    debts = SupabaseDebtsRepository(client);
    notifications = SupabaseNotificationsRepository(client);
    reports = SupabaseReportsRepository(client);
    ai = SupabaseAiRepository(client);
    push = SupabasePushRepository(client);
    detections = SupabaseDetectionsRepository(client);
  }

  late final String email;
  late final SupabaseClient client;
  late final SupabaseAuthRepository auth;
  late final SupabaseProfileRepository profile;
  late final SupabaseAccountsRepository accounts;
  late final SupabaseTransactionsRepository tx;
  late final SupabaseReconciliationRepository recon;
  late final SupabaseImportRepository imports;
  late final SupabaseBudgetRepository budgets;
  late final SupabaseRecurringRepository recurring;
  late final SupabaseGoalsRepository goals;
  late final SupabaseDebtsRepository debts;
  late final SupabaseNotificationsRepository notifications;
  late final SupabaseReportsRepository reports;
  late final SupabaseAiRepository ai;
  late final SupabasePushRepository push;
  late final SupabaseDetectionsRepository detections;

  Future<Account> account(String name) async =>
      (await accounts.list()).firstWhere((a) => a.name == name);
}

TypeMatcher<DataFailure> _failure(DataFailureCode code) =>
    isA<DataFailure>().having((f) => f.code, 'code', code);

Future<void> _post(
  _Session s,
  Account account,
  int amount,
  TransactionType type, {
  String? note,
  DateTime? date,
  String? opId,
  String? categoryId,
}) => s.tx.post(
  operationId: opId ?? _uuid.v4(),
  accountId: account.id,
  amount: Money(amount),
  type: type,
  date: date ?? DateTime.now(),
  description: note,
  categoryId: categoryId,
);

/// Wraps the real repository so a test can simulate a bad connection: 'drop' fails before the request is made;
/// 'lose-reply' makes the request (the real server records it) and then fails as if the reply never arrived.
class _FlakyTransactions implements TransactionsRepository {
  _FlakyTransactions(this.inner);

  final TransactionsRepository inner;
  final List<String> script = [];
  final List<String> attempts = [];

  static const _network = DataFailure(
    DataFailureCode.network,
    'Cannot reach FinPilot. Check your connection and try again.',
  );

  Future<void> _around(String id, Future<void> Function() call) async {
    attempts.add(id);
    final mode = script.isEmpty ? 'ok' : script.removeAt(0);
    if (mode == 'drop') throw _network;
    await call();
    if (mode == 'lose-reply') throw _network;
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
  }) => _around(
    operationId,
    () => inner.post(
      operationId: operationId,
      accountId: accountId,
      amount: amount,
      type: type,
      date: date,
      description: description,
      categoryId: categoryId,
    ),
  );

  @override
  Future<void> transfer({
    required String operationId,
    required String fromAccountId,
    required String toAccountId,
    required Money amount,
    required DateTime date,
    String? description,
  }) => _around(
    operationId,
    () => inner.transfer(
      operationId: operationId,
      fromAccountId: fromAccountId,
      toAccountId: toAccountId,
      amount: amount,
      date: date,
      description: description,
    ),
  );

  @override
  Future<LedgerPage> page({
    String? accountId,
    LedgerCursor? after,
    int limit = 30,
  }) => inner.page(accountId: accountId, after: after, limit: limit);

  @override
  Future<void> reverse({
    required String operationId,
    required String transactionId,
    required String reason,
  }) => inner.reverse(
    operationId: operationId,
    transactionId: transactionId,
    reason: reason,
  );

  @override
  Future<void> reverseTransfer({
    required String operationId,
    required String transferId,
    required String reason,
  }) => inner.reverseTransfer(
    operationId: operationId,
    transferId: transferId,
    reason: reason,
  );

  @override
  Future<void> setCategory({
    required String transactionId,
    String? categoryId,
  }) => inner.setCategory(transactionId: transactionId, categoryId: categoryId);

  @override
  Future<List<Category>> categories() => inner.categories();
}

void main() {
  if (!_enabled) {
    test(
      'local Supabase integration (skipped: pass SUPABASE_URL and SUPABASE_ANON_KEY)',
      () {},
      skip: 'SUPABASE_URL / SUPABASE_ANON_KEY not provided',
    );
    return;
  }

  final a = _Session('a');
  final b = _Session('b');
  late Account bank;
  late Account cash;

  group('auth and profile', () {
    test(
      'sign up starts a session and the profile trigger creates a profile',
      () async {
        final result = await a.auth.signUp(
          email: a.email,
          password: _password,
          fullName: '  Integration User  ',
        );
        expect(result, SignUpResult.signedIn);
        expect(a.auth.currentUser?.email, a.email);

        final profile = await a.profile.fetch();
        expect(profile, isNotNull);
        expect(profile!.fullName, 'Integration User');
        expect(profile.onboardingCompleted, isFalse);
        expect(profile.isDeletionPending, isFalse);
      },
    );

    test(
      'a wrong password gives the safe message, a right one signs in again',
      () async {
        await a.auth.signOut();
        expect(a.auth.currentUser, isNull);

        await expectLater(
          a.auth.signIn(email: a.email, password: 'not the password'),
          throwsA(
            isA<AuthFailure>()
                .having(
                  (f) => f.code,
                  'code',
                  AuthFailureCode.invalidCredentials,
                )
                .having(
                  (f) => f.message,
                  'message',
                  'Email or password is incorrect.',
                ),
          ),
        );

        await a.auth.signIn(email: a.email, password: _password);
        expect(a.auth.currentUser, isNotNull);
      },
    );

    test(
      'signing up an existing email looks like a normal sign-up (no account enumeration)',
      () async {
        final other = _Session('dup');
        await other.auth.signUp(
          email: other.email,
          password: _password,
          fullName: 'Dup',
        );
        await other.auth.signOut();
        final again = _Session('dup2');
        final result = await again.auth.signUp(
          email: other.email,
          password: _password,
          fullName: 'Dup',
        );
        expect(
          result,
          isIn(SignUpResult.values),
          reason: 'must not throw a "user exists" error',
        );
      },
    );

    test(
      'password reset completes for known and unknown addresses alike',
      () async {
        await a.auth.sendPasswordReset(a.email);
        await a.auth.sendPasswordReset(
          'nobody-${DateTime.now().microsecondsSinceEpoch}@example.test',
        );
      },
    );

    test('completing onboarding is saved', () async {
      await a.profile.completeOnboarding();
      expect((await a.profile.fetch())!.onboardingCompleted, isTrue);
    });
  });

  group('accounts', () {
    test('creates accounts and reads back balances and types', () async {
      await a.accounts.create(
        name: '  Bank  ',
        type: AccountType.bank,
        provider: 'Bank of Kigali',
        openingBalance: const Money(100000),
      );
      await a.accounts.create(
        name: 'Cash',
        type: AccountType.cash,
        openingBalance: Money.zero,
      );

      bank = await a.account('Bank');
      cash = await a.account('Cash');
      expect(bank.type, AccountType.bank);
      expect(bank.provider, 'Bank of Kigali');
      expect(bank.balance, const Money(100000));
      expect(bank.openingBalance, const Money(100000));
      expect(bank.isOverdrawn, isFalse);
      expect(cash.type, AccountType.cash);
      expect(cash.provider, isNull);
    });

    test('a user cannot create an account for someone else', () async {
      final other = _Session('x');
      await other.auth.signUp(
        email: other.email,
        password: _password,
        fullName: 'X',
      );
      final victim = a.client.auth.currentUser!.id;
      await expectLater(
        other.client.from('financial_accounts').insert({
          'user_id': victim,
          'name': 'Planted',
          'account_type': 'cash',
        }),
        throwsA(isA<PostgrestException>()),
      );
    });

    test('opening balance cannot be edited by a client', () async {
      await expectLater(
        a.client
            .from('financial_accounts')
            .update({'opening_balance': 999999})
            .eq('id', bank.id),
        throwsA(isA<PostgrestException>()),
      );
      expect((await a.account('Bank')).balance, const Money(100000));
    });
  });

  group('posting', () {
    test(
      'income and expense move the balance and appear newest first with db-computed signs',
      () async {
        await _post(a, bank, 50000, TransactionType.income, note: 'Salary');
        await _post(a, bank, 20000, TransactionType.expense, note: 'Rent');
        bank = await a.account('Bank');
        expect(bank.balance, const Money(130000));

        final page = await a.tx.page(accountId: bank.id, limit: 30);
        expect(page.hasMore, isFalse);
        expect(page.entries.map((e) => e.description), ['Rent', 'Salary']);
        expect(page.entries[0].signedAmount, const Money(-20000));
        expect(page.entries[1].signedAmount, const Money(50000));
        expect(page.entries[0].amount, const Money(20000));
      },
    );

    test('fee, refund and interest have the right signs', () async {
      await _post(a, bank, 300, TransactionType.fee, note: 'fee');
      await _post(a, bank, 100, TransactionType.refund, note: 'refund');
      await _post(a, bank, 50, TransactionType.interest, note: 'interest');
      final byNote = {
        for (final e in (await a.tx.page(
          accountId: bank.id,
          limit: 30,
        )).entries)
          e.description: e.signedAmount.amount,
      };
      expect(byNote['fee'], -300);
      expect(byNote['refund'], 100);
      expect(byNote['interest'], 50);
      expect((await a.account('Bank')).balance, const Money(129850));
    });

    test(
      'system categories are readable and the right kind is accepted',
      () async {
        final categories = await a.tx.categories();
        expect(categories, isNotEmpty);
        final expense = categories.firstWhere(
          (c) => c.kind == CategoryKind.expense,
        );
        final income = categories.firstWhere(
          (c) => c.kind == CategoryKind.income,
        );

        await _post(
          a,
          bank,
          10,
          TransactionType.expense,
          note: 'cat ok',
          categoryId: expense.id,
        );
        await expectLater(
          _post(
            a,
            bank,
            10,
            TransactionType.expense,
            note: 'cat wrong',
            categoryId: income.id,
          ),
          throwsA(_failure(DataFailureCode.validation)),
        );
        final saved = (await a.tx.page(
          accountId: bank.id,
          limit: 5,
        )).entries.firstWhere((e) => e.description == 'cat ok');
        expect(saved.categoryId, expense.id);
        await a.tx.reverse(
          operationId: _uuid.v4(),
          transactionId: saved.id,
          reason: 'tidy up',
        );
      },
    );

    test('replaying the same operation id does not post twice', () async {
      final op = _uuid.v4();
      final date = DateTime.utc(2026, 11, 1, 9);
      await _post(
        a,
        bank,
        777,
        TransactionType.income,
        note: 'idem',
        date: date,
        opId: op,
      );
      await _post(
        a,
        bank,
        777,
        TransactionType.income,
        note: 'idem',
        date: date,
        opId: op,
      );
      final matches = (await a.tx.page(
        accountId: bank.id,
        limit: 30,
      )).entries.where((e) => e.description == 'idem');
      expect(matches, hasLength(1));
    });

    test('the same operation id with different details is refused', () async {
      final op = _uuid.v4();
      final date = DateTime.utc(2026, 11, 1, 9);
      await _post(
        a,
        bank,
        5,
        TransactionType.income,
        note: 'first',
        date: date,
        opId: op,
      );
      await expectLater(
        _post(
          a,
          bank,
          6,
          TransactionType.income,
          note: 'first',
          date: date,
          opId: op,
        ),
        throwsA(_failure(DataFailureCode.idempotencyReused)),
      );
    });

    test('invalid input is rejected with plain messages', () async {
      await expectLater(
        _post(a, bank, 0, TransactionType.income),
        throwsA(_failure(DataFailureCode.validation)),
      );
      await expectLater(
        _post(
          a,
          bank,
          1,
          TransactionType.income,
          date: DateTime.now().add(const Duration(days: 10)),
        ),
        throwsA(
          _failure(DataFailureCode.validation).having(
            (f) => f.message,
            'message',
            contains('between the year 2000'),
          ),
        ),
      );
      await expectLater(
        _post(a, bank, 1, TransactionType.income, note: 'x' * 501),
        throwsA(_failure(DataFailureCode.validation)),
      );
    });
  });

  group('transfers and overdrafts', () {
    test(
      'a transfer writes both legs with their counterpart and moves both balances',
      () async {
        final before = (await a.account('Bank')).balance.amount;
        await a.tx.transfer(
          operationId: _uuid.v4(),
          fromAccountId: bank.id,
          toAccountId: cash.id,
          amount: const Money(30000),
          date: DateTime.now(),
          description: 'to wallet',
        );
        expect((await a.account('Bank')).balance.amount, before - 30000);
        expect((await a.account('Cash')).balance, const Money(30000));

        final out = (await a.tx.page(
          accountId: bank.id,
          limit: 5,
        )).entries.firstWhere((e) => e.type == TransactionType.transferOut);
        final inn = (await a.tx.page(
          accountId: cash.id,
          limit: 5,
        )).entries.firstWhere((e) => e.type == TransactionType.transferIn);
        expect(out.counterpartAccountId, cash.id);
        expect(inn.counterpartAccountId, bank.id);
        expect(out.transferId, isNotNull);
        expect(out.transferId, inn.transferId);
        expect(out.signedAmount, const Money(-30000));
        expect(inn.signedAmount, const Money(30000));
      },
    );

    test('a retried transfer creates one pair only', () async {
      final op = _uuid.v4();
      final date = DateTime.utc(2026, 10, 1, 8);
      for (var i = 0; i < 2; i++) {
        await a.tx.transfer(
          operationId: op,
          fromAccountId: bank.id,
          toAccountId: cash.id,
          amount: const Money(1),
          date: date,
          description: 'retry',
        );
      }
      final legs = (await a.tx.page(
        accountId: cash.id,
        limit: 30,
      )).entries.where((e) => e.description == 'retry');
      expect(legs, hasLength(1));
    });

    test('transferring to the same account is refused', () async {
      await expectLater(
        a.tx.transfer(
          operationId: _uuid.v4(),
          fromAccountId: bank.id,
          toAccountId: bank.id,
          amount: const Money(1),
          date: DateTime.now(),
        ),
        throwsA(_failure(DataFailureCode.validation)),
      );
    });

    test(
      'an overdraft is allowed and flagged, and clears when funded',
      () async {
        await _post(a, cash, 50000, TransactionType.expense, note: 'big spend');
        cash = await a.account('Cash');
        expect(cash.isOverdrawn, isTrue);
        expect(cash.balance.isNegative, isTrue);

        await _post(a, cash, 100000, TransactionType.income, note: 'top up');
        expect((await a.account('Cash')).isOverdrawn, isFalse);
      },
    );
  });

  group('reversals', () {
    test(
      'reversing restores the effect, keeps the original, and marks it reversed',
      () async {
        final before = (await a.account('Bank')).balance.amount;
        await _post(a, bank, 4000, TransactionType.expense, note: 'phone case');
        final original = (await a.tx.page(
          accountId: bank.id,
          limit: 5,
        )).entries.firstWhere((e) => e.description == 'phone case');
        expect(original.canReverse, isTrue);

        await a.tx.reverse(
          operationId: _uuid.v4(),
          transactionId: original.id,
          reason: 'wrong shop',
        );
        expect((await a.account('Bank')).balance.amount, before);

        final entries = (await a.tx.page(
          accountId: bank.id,
          limit: 10,
        )).entries;
        final after = entries.firstWhere((e) => e.id == original.id);
        expect(after.isReversed, isTrue);
        expect(after.canReverse, isFalse);
        final reversal = entries.firstWhere(
          (e) => e.reversalOfId == original.id,
        );
        expect(reversal.type, TransactionType.reversal);
        expect(reversal.signedAmount, const Money(4000));
      },
    );

    test('reversing twice is refused', () async {
      final target = (await a.tx.page(
        accountId: bank.id,
        limit: 10,
      )).entries.firstWhere((e) => e.description == 'phone case');
      await expectLater(
        a.tx.reverse(
          operationId: _uuid.v4(),
          transactionId: target.id,
          reason: 'again',
        ),
        throwsA(_failure(DataFailureCode.conflict)),
      );
    });

    test(
      'a transfer leg cannot be reversed and a reversal cannot be reversed',
      () async {
        final leg = (await a.tx.page(
          accountId: bank.id,
          limit: 30,
        )).entries.firstWhere((e) => e.type == TransactionType.transferOut);
        await expectLater(
          a.tx.reverse(
            operationId: _uuid.v4(),
            transactionId: leg.id,
            reason: 'try',
          ),
          throwsA(_failure(DataFailureCode.validation)),
        );
        final reversal = (await a.tx.page(
          accountId: bank.id,
          limit: 30,
        )).entries.firstWhere((e) => e.type == TransactionType.reversal);
        await expectLater(
          a.tx.reverse(
            operationId: _uuid.v4(),
            transactionId: reversal.id,
            reason: 'try',
          ),
          throwsA(_failure(DataFailureCode.validation)),
        );
      },
    );

    test('a reason is required', () async {
      final any = (await a.tx.page(accountId: bank.id, limit: 1)).entries.first;
      await expectLater(
        a.tx.reverse(
          operationId: _uuid.v4(),
          transactionId: any.id,
          reason: 'x',
        ),
        throwsA(_failure(DataFailureCode.validation)),
      );
    });
  });

  group('reversing a whole transfer', () {
    late Account from;
    late Account to;
    late String transferId;
    final reverseOp = _uuid.v4();

    test(
      'both legs are reversed together, both balances restored, originals kept',
      () async {
        final fromId = await a.accounts.create(
          name: 'TR from',
          type: AccountType.bank,
          openingBalance: const Money(10000),
        );
        final toId = await a.accounts.create(
          name: 'TR to',
          type: AccountType.cash,
          openingBalance: Money.zero,
        );
        await a.tx.transfer(
          operationId: _uuid.v4(),
          fromAccountId: fromId,
          toAccountId: toId,
          amount: const Money(4000),
          date: DateTime.now(),
          description: 'to reverse',
        );
        from = await a.account('TR from');
        to = await a.account('TR to');
        expect(from.balance, const Money(6000));
        expect(to.balance, const Money(4000));

        final leg = (await a.tx.page(
          accountId: from.id,
          limit: 5,
        )).entries.firstWhere((e) => e.type == TransactionType.transferOut);
        expect(
          leg.canReverse,
          isFalse,
          reason: 'a single leg is never reversible on its own',
        );
        expect(leg.canReverseTransfer, isTrue);
        transferId = leg.transferId!;

        await a.tx.reverseTransfer(
          operationId: reverseOp,
          transferId: transferId,
          reason: 'wrong account',
        );

        expect((await a.account('TR from')).balance, const Money(10000));
        expect((await a.account('TR to')).balance, Money.zero);

        final fromEntries = (await a.tx.page(
          accountId: from.id,
          limit: 10,
        )).entries;
        final toEntries = (await a.tx.page(
          accountId: to.id,
          limit: 10,
        )).entries;
        expect(
          fromEntries
              .firstWhere((e) => e.type == TransactionType.transferOut)
              .isReversed,
          isTrue,
        );
        expect(
          toEntries
              .firstWhere((e) => e.type == TransactionType.transferIn)
              .isReversed,
          isTrue,
        );
        expect(
          fromEntries
              .firstWhere((e) => e.type == TransactionType.reversal)
              .signedAmount,
          const Money(4000),
        );
        expect(
          toEntries
              .firstWhere((e) => e.type == TransactionType.reversal)
              .signedAmount,
          const Money(-4000),
        );
        expect(
          fromEntries,
          hasLength(2),
          reason: 'the transfer leg and its reversal, nothing else',
        );
      },
    );

    test(
      'repeating the same request returns the original result and writes nothing more',
      () async {
        await a.tx.reverseTransfer(
          operationId: reverseOp,
          transferId: transferId,
          reason: 'wrong account',
        );
        expect(
          (await a.tx.page(
            accountId: from.id,
            limit: 10,
          )).entries.where((e) => e.type == TransactionType.reversal),
          hasLength(1),
        );
        expect((await a.account('TR from')).balance, const Money(10000));
      },
    );

    test('reversing again with a new request is refused', () async {
      await expectLater(
        a.tx.reverseTransfer(
          operationId: _uuid.v4(),
          transferId: transferId,
          reason: 'again',
        ),
        throwsA(
          _failure(DataFailureCode.conflict).having(
            (f) => f.message,
            'message',
            contains('already been reversed'),
          ),
        ),
      );
    });

    test('the same operation id with a different reason is refused', () async {
      await expectLater(
        a.tx.reverseTransfer(
          operationId: reverseOp,
          transferId: transferId,
          reason: 'something else',
        ),
        throwsA(_failure(DataFailureCode.idempotencyReused)),
      );
    });

    test('a reason is required and an unknown transfer is not found', () async {
      await expectLater(
        a.tx.reverseTransfer(
          operationId: _uuid.v4(),
          transferId: transferId,
          reason: 'x',
        ),
        throwsA(_failure(DataFailureCode.validation)),
      );
      await expectLater(
        a.tx.reverseTransfer(
          operationId: _uuid.v4(),
          transferId: _uuid.v4(),
          reason: 'no such transfer',
        ),
        throwsA(_failure(DataFailureCode.notFound)),
      );
    });

    test('another user cannot reverse it', () async {
      if (b.auth.currentUser == null) {
        await b.auth.signUp(email: b.email, password: _password, fullName: 'B');
      }
      await expectLater(
        b.tx.reverseTransfer(
          operationId: _uuid.v4(),
          transferId: transferId,
          reason: 'not mine',
        ),
        throwsA(_failure(DataFailureCode.notFound)),
      );
    });

    test(
      'money already spent from the destination can still be reversed out, leaving it overdrawn',
      () async {
        final f2 = await a.accounts.create(
          name: 'TR2 from',
          type: AccountType.bank,
          openingBalance: const Money(5000),
        );
        final t2 = await a.accounts.create(
          name: 'TR2 to',
          type: AccountType.cash,
          openingBalance: Money.zero,
        );
        await a.tx.transfer(
          operationId: _uuid.v4(),
          fromAccountId: f2,
          toAccountId: t2,
          amount: const Money(3000),
          date: DateTime.now(),
        );
        await _post(
          a,
          await a.account('TR2 to'),
          2800,
          TransactionType.expense,
          note: 'spent it',
        );
        final leg = (await a.tx.page(
          accountId: f2,
          limit: 5,
        )).entries.firstWhere((e) => e.type == TransactionType.transferOut);

        await a.tx.reverseTransfer(
          operationId: _uuid.v4(),
          transferId: leg.transferId!,
          reason: 'changed my mind',
        );

        final dest = await a.account('TR2 to');
        expect(dest.balance, const Money(-2800));
        expect(dest.isOverdrawn, isTrue);
        expect((await a.account('TR2 from')).balance, const Money(5000));
      },
    );
  });

  group('balance checks (reconciliation) against the real database', () {
    late Account acct;
    final confirmOp = _uuid.v4();

    test('a preview reports the difference and writes nothing', () async {
      final id = await a.accounts.create(
        name: 'Recon',
        type: AccountType.bank,
        openingBalance: const Money(100000),
      );
      acct = await a.account('Recon');
      final entriesBefore = (await a.tx.page(
        accountId: acct.id,
        limit: 50,
      )).entries.length;

      final preview = await a.recon.preview(
        accountId: id,
        observed: const Money(125000),
      );

      expect(preview.calculated, const Money(100000));
      expect(preview.observed, const Money(125000));
      expect(preview.difference, const Money(25000));
      expect(preview.willAdjust, isTrue);
      expect(
        (await a.tx.page(accountId: id, limit: 50)).entries,
        hasLength(entriesBefore),
      );
      expect(
        await a.recon.history(id),
        isEmpty,
        reason: 'a preview records no check',
      );
      expect((await a.account('Recon')).balance, const Money(100000));
    });

    test(
      'confirming against the previewed balance books exactly one adjustment',
      () async {
        final preview = await a.recon.preview(
          accountId: acct.id,
          observed: const Money(125000),
        );
        await a.recon.confirm(
          operationId: confirmOp,
          accountId: acct.id,
          observed: const Money(125000),
          expectedCalculated: preview.calculated,
          reference: '  Bank app, 1 Dec  ',
        );

        expect((await a.account('Recon')).balance, const Money(125000));
        final adjustment = (await a.tx.page(accountId: acct.id, limit: 10))
            .entries
            .firstWhere(
              (e) => e.type == TransactionType.reconciliationAdjustment,
            );
        expect(adjustment.signedAmount, const Money(25000));
        expect(adjustment.amount, const Money(25000));

        final runs = await a.recon.history(acct.id);
        expect(runs, hasLength(1));
        expect(runs.single.status, ReconciliationStatus.adjusted);
        expect(runs.single.calculated, const Money(100000));
        expect(runs.single.observed, const Money(125000));
        expect(runs.single.difference, const Money(25000));
        expect(
          runs.single.sourceReference,
          'Bank app, 1 Dec',
          reason: 'trimmed',
        );
        expect(runs.single.sourceLabel, 'Checked by you');
      },
    );

    test(
      'repeating the same confirmation returns the original and writes nothing more',
      () async {
        await a.recon.confirm(
          operationId: confirmOp,
          accountId: acct.id,
          observed: const Money(125000),
          expectedCalculated: const Money(100000),
          reference: '  Bank app, 1 Dec  ',
        );
        expect(await a.recon.history(acct.id), hasLength(1));
        expect(
          (await a.tx.page(accountId: acct.id, limit: 20)).entries.where(
            (e) => e.type == TransactionType.reconciliationAdjustment,
          ),
          hasLength(1),
        );
        expect((await a.account('Recon')).balance, const Money(125000));
      },
    );

    test('the same operation id with different details is refused', () async {
      await expectLater(
        a.recon.confirm(
          operationId: confirmOp,
          accountId: acct.id,
          observed: const Money(1),
          expectedCalculated: const Money(100000),
        ),
        throwsA(_failure(DataFailureCode.idempotencyReused)),
      );
    });

    test(
      'a stale preview is refused with balanceChanged and books nothing',
      () async {
        final preview = await a.recon.preview(
          accountId: acct.id,
          observed: const Money(130000),
        );
        // The ledger moves after the person saw the comparison.
        await _post(a, acct, 1000, TransactionType.expense, note: 'sneaked in');
        final runsBefore = (await a.recon.history(acct.id)).length;

        await expectLater(
          a.recon.confirm(
            operationId: _uuid.v4(),
            accountId: acct.id,
            observed: const Money(130000),
            expectedCalculated: preview.calculated,
          ),
          throwsA(_failure(DataFailureCode.balanceChanged)),
        );
        expect(await a.recon.history(acct.id), hasLength(runsBefore));
        expect((await a.account('Recon')).balance, const Money(124000));

        // A fresh preview shows the new difference, and confirming against it works.
        final fresh = await a.recon.preview(
          accountId: acct.id,
          observed: const Money(130000),
        );
        expect(fresh.calculated, const Money(124000));
        expect(fresh.difference, const Money(6000));
        await a.recon.confirm(
          operationId: _uuid.v4(),
          accountId: acct.id,
          observed: const Money(130000),
          expectedCalculated: fresh.calculated,
        );
        expect((await a.account('Recon')).balance, const Money(130000));
      },
    );

    test(
      'a matching balance records a check without adding an adjustment',
      () async {
        final adjustmentsBefore =
            (await a.tx.page(accountId: acct.id, limit: 50)).entries
                .where(
                  (e) => e.type == TransactionType.reconciliationAdjustment,
                )
                .length;
        final preview = await a.recon.preview(
          accountId: acct.id,
          observed: const Money(130000),
        );
        expect(preview.willAdjust, isFalse);
        await a.recon.confirm(
          operationId: _uuid.v4(),
          accountId: acct.id,
          observed: const Money(130000),
          expectedCalculated: preview.calculated,
        );

        expect(
          (await a.tx.page(accountId: acct.id, limit: 50)).entries.where(
            (e) => e.type == TransactionType.reconciliationAdjustment,
          ),
          hasLength(adjustmentsBefore),
        );
        expect(
          (await a.recon.history(acct.id)).first.status,
          ReconciliationStatus.reconciled,
        );
      },
    );

    test(
      'an overdrawn account can be reconciled to a negative balance',
      () async {
        final preview = await a.recon.preview(
          accountId: acct.id,
          observed: const Money(-2500),
        );
        expect(preview.difference, const Money(-132500));
        await a.recon.confirm(
          operationId: _uuid.v4(),
          accountId: acct.id,
          observed: const Money(-2500),
          expectedCalculated: preview.calculated,
        );
        final after = await a.account('Recon');
        expect(after.balance, const Money(-2500));
        expect(after.isOverdrawn, isTrue);
      },
    );

    test('history is newest first', () async {
      final runs = await a.recon.history(acct.id);
      expect(runs.length, greaterThanOrEqualTo(4));
      for (var i = 1; i < runs.length; i++) {
        expect(
          runs[i - 1].createdAt.isBefore(runs[i].createdAt),
          isFalse,
          reason: 'run $i is not newer than run ${i - 1}',
        );
      }
      expect(runs.first.observed, const Money(-2500));
    });

    test(
      'another user cannot preview, confirm or read the history of this account',
      () async {
        if (b.auth.currentUser == null) {
          await b.auth.signUp(
            email: b.email,
            password: _password,
            fullName: 'B',
          );
        }
        await expectLater(
          b.recon.preview(accountId: acct.id, observed: const Money(1)),
          throwsA(_failure(DataFailureCode.notFound)),
        );
        await expectLater(
          b.recon.confirm(
            operationId: _uuid.v4(),
            accountId: acct.id,
            observed: const Money(1),
            expectedCalculated: const Money(0),
          ),
          throwsA(_failure(DataFailureCode.notFound)),
        );
        expect(await b.recon.history(acct.id), isEmpty);
      },
    );
  });

  group('CSV import against the real database', () {
    late Account acct;
    const statement =
        'Date,Description,Amount,Reference\n'
        '2026-11-01,Salary,500000,S-1\n'
        '2026-11-03,Market,-12500,\n'
        '2026-11-03,Market,-12500,\n'
        '2026-11-05,Airtime,-2000,S-4\n';
    final file = Uint8List.fromList(utf8.encode(statement));
    final hash = sha256Hex(file);
    final firstOp = _uuid.v4();

    ParsedRows parse(String csv) {
      final doc = parseCsvBytes(Uint8List.fromList(utf8.encode(csv)));
      return parseRows(doc, guessMapping(doc));
    }

    test('a dry run reports what would happen and writes nothing', () async {
      final id = await a.accounts.create(
        name: 'Imports',
        type: AccountType.bank,
        openingBalance: const Money(100000),
      );
      acct = await a.account('Imports');
      final parsed = parse(statement);
      expect(parsed.issues, isEmpty);
      expect(parsed.rows, hasLength(4));

      final report = await a.imports.dryRun(
        accountId: id,
        fileName: 'november.csv',
        fileHash: hash,
        rows: parsed.rows,
      );

      expect(report.dryRun, isTrue);
      expect(report.imported, 4);
      expect(report.duplicates, isEmpty);
      expect(report.rejected, isEmpty);
      expect(report.batchId, isNull);
      expect((await a.account('Imports')).balance, const Money(100000));
      expect(await a.imports.history(id), isEmpty);
      expect(
        await a.imports.previousImport(accountId: id, fileHash: hash),
        isNull,
      );
    });

    test(
      'committing imports every row, including two identical ones, and updates the balance',
      () async {
        final parsed = parse(statement);
        final report = await a.imports.commit(
          operationId: firstOp,
          accountId: acct.id,
          fileName: 'november.csv',
          fileHash: hash,
          rows: parsed.rows,
          allowPartial: false,
        );

        expect(report.imported, 4);
        expect(report.batchId, isNotNull);
        expect(
          (await a.account('Imports')).balance,
          const Money(100000 + 500000 - 12500 - 12500 - 2000),
        );

        final entries = (await a.tx.page(
          accountId: acct.id,
          limit: 20,
        )).entries;
        expect(entries, hasLength(4));
        expect(
          entries.where((e) => e.description == 'Market'),
          hasLength(2),
          reason: 'two genuine purchases are both kept',
        );
        final salary = entries.firstWhere((e) => e.description == 'Salary');
        expect(salary.signedAmount, const Money(500000));
        expect(salary.type, TransactionType.income);
        // Dated at midday in Kigali (UTC+2), on the date in the file.
        expect(salary.date.toUtc(), DateTime.utc(2026, 11, 1, 10));
      },
    );

    test(
      'the batch is recorded and the file is recognised afterwards',
      () async {
        final history = await a.imports.history(acct.id);
        expect(history, hasLength(1));
        expect(history.single.fileName, 'november.csv');
        expect(history.single.totalRows, 4);
        expect(history.single.importedCount, 4);
        expect(history.single.duplicateCount, 0);
        expect(history.single.rejectedCount, 0);

        final previous = await a.imports.previousImport(
          accountId: acct.id,
          fileHash: hash,
        );
        expect(previous?.id, history.single.id);
        expect(
          await a.imports.previousImport(
            accountId: acct.id,
            fileHash: sha256Hex(Uint8List.fromList([1, 2, 3])),
          ),
          isNull,
        );
      },
    );

    test(
      'repeating the same request returns the original report and imports nothing more',
      () async {
        final parsed = parse(statement);
        final again = await a.imports.commit(
          operationId: firstOp,
          accountId: acct.id,
          fileName: 'november.csv',
          fileHash: hash,
          rows: parsed.rows,
          allowPartial: false,
        );
        expect(again.imported, 4);
        expect(await a.imports.history(acct.id), hasLength(1));
        expect(
          (await a.tx.page(accountId: acct.id, limit: 20)).entries,
          hasLength(4),
        );
      },
    );

    test('the same operation id with different rows is refused', () async {
      await expectLater(
        a.imports.commit(
          operationId: firstOp,
          accountId: acct.id,
          fileName: 'november.csv',
          fileHash: hash,
          rows: parse('Date,Amount\n2026-11-01,5\n').rows,
          allowPartial: false,
        ),
        throwsA(_failure(DataFailureCode.idempotencyReused)),
      );
    });

    test(
      'importing the same file again with a new request skips every row and lists them',
      () async {
        final parsed = parse(statement);
        final dry = await a.imports.dryRun(
          accountId: acct.id,
          fileName: 'november.csv',
          fileHash: hash,
          rows: parsed.rows,
        );
        expect(dry.imported, 0);
        expect(dry.duplicates, [
          2,
          3,
          4,
          5,
        ], reason: 'every row is reported, none silently dropped');

        final report = await a.imports.commit(
          operationId: _uuid.v4(),
          accountId: acct.id,
          fileName: 'november.csv',
          fileHash: hash,
          rows: parsed.rows,
          allowPartial: false,
        );
        expect(report.imported, 0);
        expect(report.duplicates, [2, 3, 4, 5]);
        expect(
          (await a.tx.page(accountId: acct.id, limit: 20)).entries,
          hasLength(4),
        );
        expect(
          (await a.account('Imports')).balance,
          const Money(100000 + 500000 - 12500 - 12500 - 2000),
        );
        expect(
          await a.imports.history(acct.id),
          hasLength(2),
          reason: 'the attempt is recorded',
        );
      },
    );

    test(
      'an overlapping statement imports only what is new, recognising rows regardless of case and spacing',
      () async {
        final parsed = parse(
          'Date,Description,Amount\n'
          '2026-11-03,  market ,-12500\n'
          '2026-11-03,MARKET,-12500\n'
          '2026-11-03,Market,-12500\n'
          '2026-11-09,Water bill,-8000\n',
        );
        final report = await a.imports.commit(
          operationId: _uuid.v4(),
          accountId: acct.id,
          fileName: 'overlap.csv',
          fileHash: sha256Hex(Uint8List.fromList(utf8.encode('overlap'))),
          rows: parsed.rows,
          allowPartial: false,
        );
        expect(report.duplicates, [
          2,
          3,
        ], reason: 'the two markets already imported');
        expect(
          report.imported,
          2,
          reason: 'a third identical market and the water bill are new',
        );
        expect(
          (await a.tx.page(accountId: acct.id, limit: 20)).entries.where(
            (e) => e.description?.toLowerCase().trim() == 'market',
          ),
          hasLength(3),
        );
      },
    );

    test(
      'a bank reference identifies a transaction: the same one twice in a file, or from earlier, is a duplicate',
      () async {
        final parsed = parse(
          'Date,Description,Amount,Reference\n'
          '2026-11-12,One,-100,ID-77\n'
          '2026-11-13,Two,-200,ID-77\n'
          '2026-11-14,Salary again,-300,S-1\n',
        );
        final report = await a.imports.commit(
          operationId: _uuid.v4(),
          accountId: acct.id,
          fileName: 'ids.csv',
          fileHash: sha256Hex(Uint8List.fromList(utf8.encode('ids'))),
          rows: parsed.rows,
          allowPartial: false,
        );
        expect(report.imported, 1);
        expect(report.duplicates, [3, 4]);
      },
    );

    test(
      'the same bank reference in another account is a different transaction',
      () async {
        final otherId = await a.accounts.create(
          name: 'Imports 2',
          type: AccountType.cash,
          openingBalance: Money.zero,
        );
        final report = await a.imports.commit(
          operationId: _uuid.v4(),
          accountId: otherId,
          fileName: 'ids2.csv',
          fileHash: sha256Hex(Uint8List.fromList(utf8.encode('ids2'))),
          rows: parse(
            'Date,Description,Amount,Reference\n2026-11-12,One,100,ID-77\n',
          ).rows,
          allowPartial: false,
        );
        expect(report.imported, 1);
      },
    );

    test(
      'the server re-checks every row: invalid ones are reported, refused without consent, and skipped with it',
      () async {
        final rows = [
          ImportRow(
            row: 2,
            date: DateTime(2026, 11, 20),
            amount: const Money(9000),
            type: ImportRowType.income,
            description: 'good',
          ),
          ImportRow(
            row: 3,
            date: DateTime(2026, 11, 20),
            amount: Money.zero,
            type: ImportRowType.income,
            description: 'zero',
          ),
          ImportRow(
            row: 4,
            date: DateTime(1999, 1, 1),
            amount: const Money(5),
            type: ImportRowType.expense,
            description: 'ancient',
          ),
        ];
        final before = (await a.tx.page(
          accountId: acct.id,
          limit: 50,
        )).entries.length;

        final dry = await a.imports.dryRun(
          accountId: acct.id,
          fileName: 'mixed.csv',
          fileHash: sha256Hex(Uint8List.fromList(utf8.encode('mixed'))),
          rows: rows,
        );
        expect(dry.imported, 1);
        expect(dry.rejected.map((r) => (r.row, r.reason)), [
          (3, 'invalid_amount'),
          (4, 'invalid_date'),
        ]);

        await expectLater(
          a.imports.commit(
            operationId: _uuid.v4(),
            accountId: acct.id,
            fileName: 'mixed.csv',
            fileHash: sha256Hex(Uint8List.fromList(utf8.encode('mixed'))),
            rows: rows,
            allowPartial: false,
          ),
          throwsA(_failure(DataFailureCode.validation)),
        );
        expect(
          (await a.tx.page(accountId: acct.id, limit: 50)).entries,
          hasLength(before),
          reason: 'refused means nothing was written, not even the good row',
        );

        final report = await a.imports.commit(
          operationId: _uuid.v4(),
          accountId: acct.id,
          fileName: 'mixed.csv',
          fileHash: sha256Hex(Uint8List.fromList(utf8.encode('mixed'))),
          rows: rows,
          allowPartial: true,
        );
        expect(report.imported, 1);
        expect(report.rejected, hasLength(2));
        expect((await a.imports.history(acct.id)).first.rejectedCount, 2);
      },
    );

    test(
      'more than 2,000 rows is refused, and an empty import is refused',
      () async {
        final many = [
          for (var i = 0; i < 2001; i++)
            ImportRow(
              row: i + 2,
              date: DateTime(2026, 11, 1),
              amount: Money(i + 1),
              type: ImportRowType.income,
            ),
        ];
        await expectLater(
          a.imports.dryRun(
            accountId: acct.id,
            fileName: 'big.csv',
            fileHash: hash,
            rows: many,
          ),
          throwsA(
            _failure(
              DataFailureCode.validation,
            ).having((f) => f.message, 'message', contains('2,000')),
          ),
        );
        await expectLater(
          a.imports.dryRun(
            accountId: acct.id,
            fileName: 'empty.csv',
            fileHash: hash,
            rows: const [],
          ),
          throwsA(_failure(DataFailureCode.validation)),
        );
      },
    );

    test(
      'another user cannot import into this account or see its imports',
      () async {
        if (b.auth.currentUser == null) {
          await b.auth.signUp(
            email: b.email,
            password: _password,
            fullName: 'B',
          );
        }
        final rows = parse(statement).rows;
        await expectLater(
          b.imports.dryRun(
            accountId: acct.id,
            fileName: 'x.csv',
            fileHash: hash,
            rows: rows,
          ),
          throwsA(_failure(DataFailureCode.notFound)),
        );
        await expectLater(
          b.imports.commit(
            operationId: _uuid.v4(),
            accountId: acct.id,
            fileName: 'x.csv',
            fileHash: hash,
            rows: rows,
            allowPartial: false,
          ),
          throwsA(_failure(DataFailureCode.notFound)),
        );
        expect(await b.imports.history(acct.id), isEmpty);
        expect(
          await b.imports.previousImport(accountId: acct.id, fileHash: hash),
          isNull,
        );
      },
    );

    test(
      'clients cannot create import batches or csv transactions any other way',
      () async {
        await expectLater(
          a.client.from('import_batches').insert({
            'user_id': a.client.auth.currentUser!.id,
            'account_id': acct.id,
            'file_name': 'forged.csv',
            'file_hash': hash,
            'total_rows': 1,
            'imported_count': 1,
            'duplicate_count': 0,
            'rejected_count': 0,
          }),
          throwsA(isA<PostgrestException>()),
        );
        await expectLater(
          a.client.rpc(
            'post_transaction',
            params: {
              'p_operation_id': _uuid.v4(),
              'p_account_id': acct.id,
              'p_amount': 1,
              'p_transaction_type': 'income',
              'p_description': 'x',
              'p_transaction_date': DateTime.now().toUtc().toIso8601String(),
              'p_source': 'csv',
              'p_source_reference': 'forged',
            },
          ),
          throwsA(isA<PostgrestException>()),
        );
      },
    );
  });

  group('the offline queue against the real server', () {
    late Account acct;
    late Account other;
    late String userId;

    OutboxEngine engineFor(
      _FlakyTransactions repo,
      InMemoryOutboxStore store, {
      DateTime Function()? now,
    }) => OutboxEngine(store: store, transactions: repo, now: now);

    OutboxItem postItem(
      String id,
      int amount,
      String note, {
      String? account,
      DateTime? date,
      DateTime? created,
    }) => OutboxItem.post(
      id: id,
      userId: userId,
      accountId: account ?? acct.id,
      amount: Money(amount),
      type: TransactionType.expense,
      date: date ?? DateTime.now(),
      createdAt: created ?? DateTime.now(),
      description: note,
    );

    Future<int> entriesNamed(String note, [Account? account]) async =>
        (await a.tx.page(
          accountId: (account ?? acct).id,
          limit: 50,
        )).entries.where((e) => e.description == note).length;

    test('set-up: an account to queue into', () async {
      userId = a.client.auth.currentUser!.id;
      await a.accounts.create(
        name: 'Queue',
        type: AccountType.bank,
        openingBalance: const Money(100000),
      );
      acct = await a.account('Queue');
      await a.accounts.create(
        name: 'Queue 2',
        type: AccountType.cash,
        openingBalance: Money.zero,
      );
      other = await a.account('Queue 2');
    });

    test(
      'a queued entry reaches the server once, under the operation id it was saved with',
      () async {
        final repo = _FlakyTransactions(a.tx);
        final store = InMemoryOutboxStore();
        final engine = engineFor(repo, store);
        await engine.load(userId);
        final id = _uuid.v4();
        await engine.enqueue(postItem(id, 1200, 'queued once'));

        final result = await engine.sync();

        expect(result.sent, 1);
        expect(repo.attempts, [id]);
        expect(await entriesNamed('queued once'), 1);
        expect(store.saved, isEmpty);
        expect((await a.account('Queue')).balance, const Money(98800));
      },
    );

    test(
      'a request that reached the real server but whose reply was lost is repeated and recorded exactly once',
      () async {
        final repo = _FlakyTransactions(a.tx)..script.addAll(['lose-reply']);
        final store = InMemoryOutboxStore();
        var clock = DateTime.now();
        final engine = engineFor(repo, store, now: () => clock);
        await engine.load(userId);
        final id = _uuid.v4();
        await engine.enqueue(postItem(id, 3000, 'lost reply'));

        await engine.sync();
        expect(
          await entriesNamed('lost reply'),
          1,
          reason: 'the server did record it',
        );
        expect(
          engine.items.single.state,
          OutboxState.queued,
          reason: 'the phone cannot know, so it keeps the entry',
        );

        clock = clock.add(const Duration(minutes: 1));
        final retry = await engine.sync();

        expect(retry.sent, 1);
        expect(repo.attempts, [
          id,
          id,
        ], reason: 'the same operation id both times');
        expect(
          await entriesNamed('lost reply'),
          1,
          reason: 'the real server recognised the repeat',
        );
        expect(
          (await a.account('Queue')).balance,
          const Money(95800),
          reason: 'charged once, not twice',
        );
      },
    );

    test(
      'after an app restart the saved entry is sent with its original id and recorded once',
      () async {
        final store = InMemoryOutboxStore();
        final first = engineFor(
          _FlakyTransactions(a.tx)..script.addAll(['lose-reply']),
          store,
        );
        await first.load(userId);
        final id = _uuid.v4();
        await first.enqueue(postItem(id, 450, 'across restart'));
        await first.sync();
        expect(await entriesNamed('across restart'), 1);

        // The app is closed and reopened: a new engine reads the same storage.
        final repo = _FlakyTransactions(a.tx);
        final reopened = engineFor(
          repo,
          store,
          now: () => DateTime.now().add(const Duration(hours: 1)),
        );
        await reopened.load(userId);
        expect(reopened.items.single.id, id);
        await reopened.sync();

        expect(repo.attempts, [id]);
        expect(await entriesNamed('across restart'), 1);
        expect(reopened.items, isEmpty);
      },
    );

    test(
      'a dropped connection keeps the entry and retries later; nothing is posted until it gets through',
      () async {
        final repo = _FlakyTransactions(a.tx)..script.addAll(['drop', 'drop']);
        final store = InMemoryOutboxStore();
        var clock = DateTime.now();
        final engine = engineFor(repo, store, now: () => clock);
        await engine.load(userId);
        await engine.enqueue(postItem(_uuid.v4(), 800, 'eventually'));

        await engine.sync();
        expect(await entriesNamed('eventually'), 0);
        expect(engine.items.single.attempts, 1);

        clock = clock.add(const Duration(seconds: 6));
        await engine.sync();
        expect(await entriesNamed('eventually'), 0);
        expect(engine.items.single.attempts, 2);

        clock = clock.add(const Duration(seconds: 30));
        final r = await engine.sync();
        expect(r.sent, 1);
        expect(await entriesNamed('eventually'), 1);
      },
    );

    test(
      'a queued transfer arrives as one pair, once, even when the first reply is lost',
      () async {
        final repo = _FlakyTransactions(a.tx)..script.addAll(['lose-reply']);
        final store = InMemoryOutboxStore();
        var clock = DateTime.now();
        final engine = engineFor(repo, store, now: () => clock);
        await engine.load(userId);
        final id = _uuid.v4();
        await engine.enqueue(
          OutboxItem.transfer(
            id: id,
            userId: userId,
            fromAccountId: acct.id,
            toAccountId: other.id,
            amount: const Money(2500),
            date: DateTime.now(),
            createdAt: DateTime.now(),
            description: 'queued transfer',
          ),
        );
        final before = (await a.account('Queue 2')).balance.amount;

        await engine.sync();
        clock = clock.add(const Duration(minutes: 1));
        await engine.sync();

        expect(repo.attempts, [id, id]);
        expect(
          (await a.account('Queue 2')).balance.amount,
          before + 2500,
          reason: 'received once',
        );
        expect(
          await entriesNamed('queued transfer'),
          1,
          reason: 'one out leg on the source',
        );
        expect(
          await entriesNamed('queued transfer', other),
          1,
          reason: 'one in leg on the destination',
        );
      },
    );

    test('entries are sent in the order they were saved', () async {
      final repo = _FlakyTransactions(a.tx);
      final store = InMemoryOutboxStore();
      final engine = engineFor(repo, store);
      await engine.load(userId);
      final t = DateTime.now();
      final late = _uuid.v4();
      final early = _uuid.v4();
      await engine.enqueue(
        postItem(
          late,
          11,
          'order late',
          created: t.add(const Duration(seconds: 5)),
        ),
      );
      await engine.enqueue(postItem(early, 22, 'order early', created: t));

      await engine.sync();

      expect(repo.attempts, [early, late]);
    });

    test(
      'the server refusing an entry flags it with a plain reason, and the entries after it still go',
      () async {
        await a.accounts.create(
          name: 'Queue archived',
          type: AccountType.other,
          openingBalance: Money.zero,
        );
        final archived = await a.account('Queue archived');
        await a.accounts.archive(archived.id);

        final repo = _FlakyTransactions(a.tx);
        final store = InMemoryOutboxStore();
        final engine = engineFor(repo, store);
        await engine.load(userId);
        final t = DateTime.now();
        await engine.enqueue(
          postItem(
            _uuid.v4(),
            5,
            'to archived',
            account: archived.id,
            created: t,
          ),
        );
        await engine.enqueue(
          postItem(
            _uuid.v4(),
            6,
            'future date',
            date: DateTime.now().add(const Duration(days: 30)),
            created: t.add(const Duration(seconds: 1)),
          ),
        );
        await engine.enqueue(
          postItem(
            _uuid.v4(),
            7,
            'fine one',
            created: t.add(const Duration(seconds: 2)),
          ),
        );

        final result = await engine.sync();

        expect(result.needsReview, 2);
        expect(result.sent, 1);
        final byNote = {for (final i in engine.items) i.description: i};
        expect(byNote['to archived']!.state, OutboxState.needsReview);
        expect(byNote['to archived']!.message, 'That account is archived.');
        expect(byNote['future date']!.state, OutboxState.needsReview);
        expect(
          byNote['future date']!.message,
          contains('between the year 2000'),
        );
        expect(await entriesNamed('fine one'), 1);

        // Never retried by itself, and never lost.
        final calls = repo.attempts.length;
        await engine.sync(force: true);
        expect(repo.attempts, hasLength(calls));
        expect(engine.items, hasLength(2));
      },
    );

    test(
      'an entry for an account that belongs to someone else is refused, not sent',
      () async {
        if (b.auth.currentUser == null) {
          await b.auth.signUp(
            email: b.email,
            password: _password,
            fullName: 'B',
          );
        }
        final bUser = b.client.auth.currentUser!.id;
        final repo = _FlakyTransactions(b.tx);
        final engine = engineFor(repo, InMemoryOutboxStore());
        await engine.load(bUser);
        await engine.enqueue(
          OutboxItem.post(
            id: _uuid.v4(),
            userId: bUser,
            accountId: acct.id,
            amount: const Money(1),
            type: TransactionType.expense,
            date: DateTime.now(),
            createdAt: DateTime.now(),
            description: 'not mine',
          ),
        );

        final r = await engine.sync();

        expect(r.needsReview, 1);
        expect(engine.items.single.state, OutboxState.needsReview);
        expect(await entriesNamed('not mine'), 0);
      },
    );

    test(
      'a refused entry can be retried by the person once the cause is gone',
      () async {
        await a.accounts.create(
          name: 'Queue back',
          type: AccountType.other,
          openingBalance: Money.zero,
        );
        final back = await a.account('Queue back');
        final repo = _FlakyTransactions(a.tx);
        final engine = engineFor(repo, InMemoryOutboxStore());
        await engine.load(userId);
        await engine.enqueue(
          postItem(
            _uuid.v4(),
            9,
            'retry me',
            account: back.id,
            date: DateTime.now().add(const Duration(days: 30)),
          ),
        );
        await engine.sync();
        expect(engine.items.single.state, OutboxState.needsReview);
        expect(await entriesNamed('retry me', back), 0);

        // The cause is a bad date; nothing can fix that, so the person deletes it.
        await engine.discard(engine.items.single.id);
        expect(engine.items, isEmpty);
        expect(
          await entriesNamed('retry me', back),
          0,
          reason: 'discarding never sends',
        );
      },
    );
  });

  group('activity paging against the real PostgREST keyset filter', () {
    test(
      '45 entries sharing one timestamp page without repeats or gaps',
      () async {
        final paging = await a.accounts.create(
          name: 'Paging',
          type: AccountType.other,
          openingBalance: Money.zero,
        );
        final account = (await a.accounts.list()).firstWhere(
          (x) => x.id == paging,
        );
        final same = DateTime.utc(2026, 6, 15, 10);
        for (var i = 0; i < 45; i++) {
          await _post(
            a,
            account,
            1 + i,
            TransactionType.income,
            note: 'same $i',
            date: same,
          );
        }

        final seen = <String>[];
        LedgerCursor? cursor;
        var pages = 0;
        while (true) {
          final page = await a.tx.page(
            accountId: account.id,
            after: cursor,
            limit: 20,
          );
          seen.addAll(page.entries.map((e) => e.id));
          pages++;
          if (!page.hasMore) break;
          cursor = page.nextCursor;
          expect(pages, lessThan(10), reason: 'paging must terminate');
        }
        expect(pages, 3);
        expect(seen, hasLength(45));
        expect(seen.toSet(), hasLength(45), reason: 'no repeats');
      },
    );

    test(
      'entries on different timestamps come back newest first across pages',
      () async {
        final id = await a.accounts.create(
          name: 'Ordered',
          type: AccountType.other,
          openingBalance: Money.zero,
        );
        final account = (await a.accounts.list()).firstWhere((x) => x.id == id);
        for (var i = 0; i < 35; i++) {
          await _post(
            a,
            account,
            1 + i,
            TransactionType.income,
            note: 'n$i',
            date: DateTime.utc(2026, 1, 1).add(Duration(hours: i)),
          );
        }
        final first = await a.tx.page(accountId: account.id, limit: 30);
        expect(first.hasMore, isTrue);
        final second = await a.tx.page(
          accountId: account.id,
          after: first.nextCursor,
          limit: 30,
        );
        expect(second.hasMore, isFalse);
        final all = [
          ...first.entries,
          ...second.entries,
        ].map((e) => e.description).toList();
        expect(all, [for (var i = 34; i >= 0; i--) 'n$i']);
      },
    );

    test('the all-accounts list also pages', () async {
      final first = await a.tx.page(limit: 10);
      expect(first.entries, hasLength(10));
      expect(first.hasMore, isTrue);
      final second = await a.tx.page(after: first.nextCursor, limit: 10);
      expect(
        second.entries
            .map((e) => e.id)
            .toSet()
            .intersection(first.entries.map((e) => e.id).toSet()),
        isEmpty,
      );
    });
  });

  group('isolation between users', () {
    test('user B sees none of user A data', () async {
      if (b.auth.currentUser == null) {
        expect(
          await b.auth.signUp(
            email: b.email,
            password: _password,
            fullName: 'B',
          ),
          SignUpResult.signedIn,
        );
      }
      expect(await b.accounts.list(), isEmpty);
      expect((await b.tx.page(limit: 30)).entries, isEmpty);
    });

    test(
      'user B cannot post to, transfer from, or reverse in user A accounts',
      () async {
        await expectLater(
          _post(b, bank, 5, TransactionType.income),
          throwsA(_failure(DataFailureCode.notFound)),
        );
        final bCash = await b.accounts.create(
          name: 'B cash',
          type: AccountType.cash,
          openingBalance: Money.zero,
        );
        await expectLater(
          b.tx.transfer(
            operationId: _uuid.v4(),
            fromAccountId: bank.id,
            toAccountId: bCash,
            amount: const Money(1),
            date: DateTime.now(),
          ),
          throwsA(_failure(DataFailureCode.notFound)),
        );
        final aEntry = (await a.tx.page(
          accountId: bank.id,
          limit: 1,
        )).entries.first;
        await expectLater(
          b.tx.reverse(
            operationId: _uuid.v4(),
            transactionId: aEntry.id,
            reason: 'not mine',
          ),
          throwsA(_failure(DataFailureCode.notFound)),
        );
      },
    );

    test('operation ids are per user', () async {
      final bAccount = (await b.accounts.list()).first;
      final op = _uuid.v4();
      final date = DateTime.utc(2026, 5, 5, 5);
      await _post(
        a,
        bank,
        11,
        TransactionType.income,
        note: 'shared op',
        date: date,
        opId: op,
      );
      await _post(
        b,
        bAccount,
        11,
        TransactionType.income,
        note: 'shared op',
        date: date,
        opId: op,
      );
      expect(
        (await b.tx.page(
          accountId: bAccount.id,
          limit: 10,
        )).entries.where((e) => e.description == 'shared op'),
        hasLength(1),
      );
    });
  });

  group('archiving', () {
    test(
      'an archived account disappears from the list and refuses new entries',
      () async {
        final id = await a.accounts.create(
          name: 'Old',
          type: AccountType.other,
          openingBalance: const Money(5),
        );
        final old = (await a.accounts.list()).firstWhere((x) => x.id == id);
        await a.accounts.archive(id);
        expect((await a.accounts.list()).any((x) => x.id == id), isFalse);
        await expectLater(
          _post(a, old, 1, TransactionType.income),
          throwsA(_failure(DataFailureCode.conflict)),
        );
      },
    );
  });

  group('budgets and category changes against the real database', () {
    final c = _Session('budget');
    late Account wallet;
    late Category food;
    late Category transport;
    late Category salary;
    // The profile's timezone is Africa/Kigali (UTC+2); that decides which month "now" belongs to.
    final now = DateTime.now().toUtc().add(const Duration(hours: 2));
    final month = DateTime(now.year, now.month);

    test('an empty month has no budget and nothing to assign', () async {
      await c.auth.signUp(
        email: c.email,
        password: _password,
        fullName: 'Budget User',
      );
      await c.profile.completeOnboarding();
      await c.accounts.create(
        name: 'Wallet',
        type: AccountType.cash,
        openingBalance: const Money(50000),
      );
      wallet = await c.account('Wallet');
      final cats = await c.tx.categories();
      food = cats.firstWhere((x) => x.kind == CategoryKind.expense);
      transport = cats.lastWhere((x) => x.kind == CategoryKind.expense);
      salary = cats.firstWhere((x) => x.kind == CategoryKind.income);
      expect(food.id, isNot(transport.id));

      final status = await c.budgets.status(month);
      expect(status.exists, isFalse);
      expect(status.receivedIncome.amount, 0);
      expect(status.available.amount, 0);
      expect(status.categories, isEmpty);
    });

    test(
      'an opening balance is not income, so nothing can be assigned before income arrives',
      () async {
        await expectLater(
          c.budgets.setAllocation(
            month: month,
            categoryId: food.id,
            amount: const Money(1),
          ),
          throwsA(_failure(DataFailureCode.validation)),
        );
      },
    );

    test('received income can be assigned, but never more than it', () async {
      await _post(
        c,
        wallet,
        100000,
        TransactionType.income,
        categoryId: salary.id,
      );
      var status = await c.budgets.status(month);
      expect(status.receivedIncome.amount, 100000);
      expect(status.available.amount, 100000);

      await c.budgets.setAllocation(
        month: month,
        categoryId: food.id,
        amount: const Money(60000),
      );
      await c.budgets.setAllocation(
        month: month,
        categoryId: transport.id,
        amount: const Money(40000),
      );
      await expectLater(
        c.budgets.setAllocation(
          month: month,
          categoryId: transport.id,
          amount: const Money(40001),
        ),
        throwsA(_failure(DataFailureCode.validation)),
      );
      status = await c.budgets.status(month);
      expect(status.allocated.amount, 100000);
      expect(status.unallocated.amount, 0);
      expect(status.exists, isTrue);
      expect(status.categories.map((x) => x.allocated.amount).toSet(), {
        60000,
        40000,
      });
    });

    test(
      'spending, a refund and a category change are reflected by the database figures',
      () async {
        await _post(
          c,
          wallet,
          15000,
          TransactionType.expense,
          categoryId: food.id,
          note: 'Market',
        );
        await _post(
          c,
          wallet,
          4000,
          TransactionType.refund,
          categoryId: food.id,
          note: 'Returned',
        );
        await _post(c, wallet, 9000, TransactionType.expense, note: 'Unsorted');

        var status = await c.budgets.status(month);
        BudgetCategory row(String id) =>
            status.categories.firstWhere((x) => x.categoryId == id);
        expect(
          row(food.id).spent.amount,
          11000,
          reason: '15,000 spent less the 4,000 refund',
        );
        expect(status.uncategorisedSpent.amount, 9000);
        expect(status.totalSpent.amount, 20000);

        final unsorted = (await c.tx.page(
          accountId: wallet.id,
          limit: 20,
        )).entries.firstWhere((e) => e.description == 'Unsorted');
        await c.tx.setCategory(
          transactionId: unsorted.id,
          categoryId: transport.id,
        );
        status = await c.budgets.status(month);
        expect(row(transport.id).spent.amount, 9000);
        expect(status.uncategorisedSpent.amount, 0);

        await c.tx.setCategory(transactionId: unsorted.id, categoryId: null);
        status = await c.budgets.status(month);
        expect(
          status.uncategorisedSpent.amount,
          9000,
          reason: 'clearing a category is also recorded',
        );
      },
    );

    test(
      'a category of the wrong kind, or on a transfer, is refused',
      () async {
        final expense = (await c.tx.page(
          accountId: wallet.id,
          limit: 20,
        )).entries.firstWhere((e) => e.description == 'Market');
        await expectLater(
          c.tx.setCategory(transactionId: expense.id, categoryId: salary.id),
          throwsA(_failure(DataFailureCode.validation)),
        );
        await c.accounts.create(
          name: 'Other',
          type: AccountType.cash,
          openingBalance: const Money(1000),
        );
        await c.tx.transfer(
          operationId: _uuid.v4(),
          fromAccountId: wallet.id,
          toAccountId: (await c.account('Other')).id,
          amount: const Money(500),
          date: DateTime.now(),
        );
        final leg = (await c.tx.page(
          accountId: wallet.id,
          limit: 30,
        )).entries.firstWhere((e) => e.transferId != null);
        await expectLater(
          c.tx.setCategory(transactionId: leg.id, categoryId: food.id),
          throwsA(_failure(DataFailureCode.validation)),
        );
      },
    );

    test(
      "another user cannot see or change this user's budget or categorisation",
      () async {
        final status = await b.budgets.status(month);
        expect(status.exists, isFalse);
        expect(status.allocated.amount, 0);
        final mine = (await c.tx.page(
          accountId: wallet.id,
          limit: 20,
        )).entries.first;
        await expectLater(
          b.tx.setCategory(transactionId: mine.id, categoryId: food.id),
          throwsA(isA<DataFailure>()),
        );
      },
    );

    test(
      'planning mode is a forecast: it allows assigning but never counts as received',
      () async {
        final next = DateTime(month.year, month.month + 1);
        await c.budgets.setMode(
          month: next,
          mode: BudgetMode.planning,
          plannedIncome: const Money(80000),
        );
        await c.budgets.setAllocation(
          month: next,
          categoryId: food.id,
          amount: const Money(80000),
        );
        await expectLater(
          c.budgets.setAllocation(
            month: next,
            categoryId: transport.id,
            amount: const Money(1),
          ),
          throwsA(_failure(DataFailureCode.validation)),
        );
        final status = await c.budgets.status(next);
        expect(status.mode, BudgetMode.planning);
        expect(status.plannedIncome?.amount, 80000);
        expect(status.receivedIncome.amount, 0);

        await expectLater(
          c.budgets.setMode(month: next, mode: BudgetMode.planning),
          throwsA(_failure(DataFailureCode.validation)),
          reason: 'a forecast needs an amount',
        );
        await c.budgets.setMode(month: next, mode: BudgetMode.received);
        final back = await c.budgets.status(next);
        expect(back.mode, BudgetMode.received);
        expect(back.plannedIncome, isNull);
        expect(
          back.allocated.amount,
          80000,
          reason: 'allocations are kept; the month is now over-assigned',
        );
        expect(back.unallocated.amount, -80000);
      },
    );

    test(
      'lowering an allocation is allowed even when over-assigned, and 0 removes it',
      () async {
        final next = DateTime(month.year, month.month + 1);
        await c.budgets.setAllocation(
          month: next,
          categoryId: food.id,
          amount: const Money(30000),
        );
        await c.budgets.setAllocation(
          month: next,
          categoryId: food.id,
          amount: Money.zero,
        );
        expect((await c.budgets.status(next)).categories, isEmpty);
      },
    );

    test(
      'while deletion is pending the plan is read-only but still readable',
      () async {
        await c.profile.requestDeletion();
        await expectLater(
          c.budgets.setAllocation(
            month: month,
            categoryId: food.id,
            amount: const Money(1),
          ),
          throwsA(_failure(DataFailureCode.readOnly)),
        );
        await expectLater(
          c.budgets.setMode(
            month: month,
            mode: BudgetMode.planning,
            plannedIncome: const Money(1),
          ),
          throwsA(_failure(DataFailureCode.readOnly)),
        );
        final any = (await c.tx.page(
          accountId: wallet.id,
          limit: 20,
        )).entries.firstWhere((e) => e.description == 'Market');
        await expectLater(
          c.tx.setCategory(transactionId: any.id, categoryId: transport.id),
          throwsA(_failure(DataFailureCode.readOnly)),
        );
        expect((await c.budgets.status(month)).allocated.amount, 100000);
      },
    );
  });

  group('recurring income and bills against the real database', () {
    final r = _Session('bills');
    late Account wallet;
    late Category housing;
    late Category salary;
    late String rentId;
    late String salaryId;
    // The profile's timezone is Africa/Kigali (UTC+2).
    final kigali = DateTime.now().toUtc().add(const Duration(hours: 2));
    final today = DateTime(kigali.year, kigali.month, kigali.day);
    DateTime inDays(int n) => DateTime(today.year, today.month, today.day + n);

    Future<RecurringOccurrence> occurrenceOf(String itemId) async =>
        (await r.recurring.overview()).occurrences.firstWhere(
          (o) => o.itemId == itemId,
        );

    test(
      'a new bill creates due dates, posts nothing and changes no balance',
      () async {
        await r.auth.signUp(
          email: r.email,
          password: _password,
          fullName: 'Bills User',
        );
        await r.profile.completeOnboarding();
        await r.accounts.create(
          name: 'Wallet',
          type: AccountType.cash,
          openingBalance: const Money(500000),
        );
        wallet = await r.account('Wallet');
        final cats = await r.tx.categories();
        housing = cats.firstWhere((c) => c.kind == CategoryKind.expense);
        salary = cats.firstWhere((c) => c.kind == CategoryKind.income);

        expect((await r.recurring.overview()).items, isEmpty);
        rentId = await r.recurring.create(
          kind: RecurringKind.bill,
          name: 'Rent',
          amount: const Money(80000),
          frequency: RecurringFrequency.monthly,
          startDate: inDays(5),
          accountId: wallet.id,
          categoryId: housing.id,
        );
        final overview = await r.recurring.overview();
        expect(overview.today, today, reason: 'today is the profile\'s today');
        final item = overview.items.single;
        expect(item.name, 'Rent');
        expect(item.status, RecurringStatus.active);
        expect(item.nextDue, inDays(5));
        final occ = overview.occurrences
            .where((o) => o.itemId == rentId)
            .toList();
        expect(
          occ.length,
          2,
          reason: 'this month\'s due date and the next, inside 60 days',
        );
        expect(occ.first.dueDate, inDays(5));
        expect(occ.first.status, OccurrenceStatus.upcoming);
        expect(occ.first.expected.amount, 80000);
        expect(
          (await r.accounts.list())
              .firstWhere((a) => a.id == wallet.id)
              .balance
              .amount,
          500000,
        );
        expect(
          (await r.tx.page(accountId: wallet.id, limit: 20)).entries,
          isEmpty,
        );
      },
    );

    test('invalid input is refused with plain messages', () async {
      Future<void> bad(Future<String> Function() call) =>
          expectLater(call(), throwsA(_failure(DataFailureCode.validation)));
      await bad(
        () => r.recurring.create(
          kind: RecurringKind.bill,
          name: '  ',
          amount: const Money(1),
          frequency: RecurringFrequency.monthly,
          startDate: today,
        ),
      );
      await bad(
        () => r.recurring.create(
          kind: RecurringKind.bill,
          name: 'X',
          amount: const Money(0),
          frequency: RecurringFrequency.monthly,
          startDate: today,
        ),
      );
      await bad(
        () => r.recurring.create(
          kind: RecurringKind.bill,
          name: 'X',
          amount: const Money(1),
          frequency: RecurringFrequency.monthly,
          startDate: inDays(-400),
        ),
      );
      await bad(
        () => r.recurring.create(
          kind: RecurringKind.bill,
          name: 'X',
          amount: const Money(1),
          frequency: RecurringFrequency.monthly,
          startDate: today,
          categoryId: salary.id,
        ),
      );
      expect(
        (await r.recurring.overview()).items.length,
        1,
        reason: 'nothing was created by the refused calls',
      );
    });

    test(
      'the month schedule is a forecast and never counts as received income',
      () async {
        salaryId = await r.recurring.create(
          kind: RecurringKind.income,
          name: 'Salary',
          amount: const Money(300000),
          frequency: RecurringFrequency.monthly,
          startDate: inDays(2),
          accountId: wallet.id,
          categoryId: salary.id,
        );
        // The salary and the rent can fall in different months (near a month end), so each is looked up in its own.
        final payday = (await occurrenceOf(salaryId)).dueDate;
        final rentDay = (await occurrenceOf(rentId)).dueDate;
        final incomeMonth = await r.recurring.monthSchedule(
          DateTime(payday.year, payday.month),
        );
        final billMonth = await r.recurring.monthSchedule(
          DateTime(rentDay.year, rentDay.month),
        );
        expect(
          incomeMonth.scheduledIncome.amount,
          greaterThanOrEqualTo(300000),
        );
        expect(billMonth.scheduledBills.amount, greaterThanOrEqualTo(80000));
        final budget = await r.budgets.status(
          DateTime(today.year, today.month),
        );
        expect(
          budget.receivedIncome.amount,
          0,
          reason: 'nothing has been received',
        );
      },
    );

    test(
      'a partial payment is an ordinary expense in the bill\'s category',
      () async {
        final occ = await occurrenceOf(rentId);
        await r.recurring.recordPayment(
          operationId: _uuid.v4(),
          occurrenceId: occ.id,
          accountId: wallet.id,
          amount: const Money(30000),
          date: DateTime.now(),
        );
        final after = await occurrenceOf(rentId);
        expect(after.paid.amount, 30000);
        expect(after.status, OccurrenceStatus.partial);
        expect(after.remaining.amount, 50000);

        final entry = (await r.tx.page(
          accountId: wallet.id,
          limit: 20,
        )).entries.single;
        expect(entry.type, TransactionType.expense);
        expect(entry.description, 'Rent');
        expect(entry.categoryId, housing.id);
        expect(
          (await r.accounts.list())
              .firstWhere((a) => a.id == wallet.id)
              .balance
              .amount,
          470000,
        );
      },
    );

    test('a retry with the same operation id is recorded once', () async {
      final occ = await occurrenceOf(rentId);
      final op = _uuid.v4();
      for (var i = 0; i < 3; i++) {
        await r.recurring.recordPayment(
          operationId: op,
          occurrenceId: occ.id,
          accountId: wallet.id,
          amount: const Money(20000),
          date: DateTime(today.year, today.month, today.day, 12),
        );
      }
      expect(
        (await occurrenceOf(rentId)).paid.amount,
        50000,
        reason: '30,000 and one 20,000',
      );
      expect(
        (await r.accounts.list())
            .firstWhere((a) => a.id == wallet.id)
            .balance
            .amount,
        450000,
      );
    });

    test(
      'paying the rest settles it; reversing a payment reopens it',
      () async {
        final occ = await occurrenceOf(rentId);
        await r.recurring.recordPayment(
          operationId: _uuid.v4(),
          occurrenceId: occ.id,
          accountId: wallet.id,
          amount: const Money(30000),
          date: DateTime.now(),
          description: 'Rent, rest',
        );
        expect((await occurrenceOf(rentId)).status, OccurrenceStatus.paid);

        final last = (await r.tx.page(
          accountId: wallet.id,
          limit: 20,
        )).entries.firstWhere((e) => e.description == 'Rent, rest');
        await r.tx.reverse(
          operationId: _uuid.v4(),
          transactionId: last.id,
          reason: 'paid twice by mistake',
        );
        final reopened = await occurrenceOf(rentId);
        expect(reopened.paid.amount, 50000);
        expect(reopened.status, OccurrenceStatus.partial);
      },
    );

    test(
      'an occurrence with a payment cannot be skipped; an untouched one can, and is then unpayable',
      () async {
        final occs = (await r.recurring.overview()).occurrences
            .where((o) => o.itemId == rentId)
            .toList();
        await expectLater(
          r.recurring.setSkipped(occs.first.id, skipped: true),
          throwsA(_failure(DataFailureCode.conflict)),
        );
        await r.recurring.setSkipped(occs.last.id, skipped: true);
        expect((await occurrenceOf(rentId)).id, occs.first.id);
        final skipped = (await r.recurring.overview()).occurrences.firstWhere(
          (o) => o.id == occs.last.id,
        );
        expect(skipped.status, OccurrenceStatus.skipped);
        await expectLater(
          r.recurring.recordPayment(
            operationId: _uuid.v4(),
            occurrenceId: occs.last.id,
            accountId: wallet.id,
            amount: const Money(1),
            date: DateTime.now(),
          ),
          throwsA(_failure(DataFailureCode.conflict)),
        );
        await r.recurring.setSkipped(occs.last.id, skipped: false);
        expect(
          (await r.recurring.overview()).occurrences
              .firstWhere((o) => o.id == occs.last.id)
              .status,
          OccurrenceStatus.upcoming,
        );
      },
    );

    test(
      'receiving scheduled income counts as received only once it is recorded',
      () async {
        final occ = await occurrenceOf(salaryId);
        await r.recurring.recordPayment(
          operationId: _uuid.v4(),
          occurrenceId: occ.id,
          accountId: wallet.id,
          amount: const Money(300000),
          date: DateTime.now(),
        );
        final budget = await r.budgets.status(
          DateTime(today.year, today.month),
        );
        expect(budget.receivedIncome.amount, 300000);
        expect((await occurrenceOf(salaryId)).status, OccurrenceStatus.paid);
      },
    );

    test(
      'changing the amount leaves what was paid, and moves only untouched future dates',
      () async {
        await r.recurring.update(
          id: rentId,
          name: 'Rent',
          amount: const Money(90000),
          frequency: RecurringFrequency.monthly,
          startDate: inDays(5),
          accountId: wallet.id,
          categoryId: housing.id,
        );
        final occs = (await r.recurring.overview()).occurrences
            .where((o) => o.itemId == rentId)
            .toList();
        expect(
          occs.first.expected.amount,
          80000,
          reason: 'it has a payment, so it keeps what was expected',
        );
        expect(
          occs.last.expected.amount,
          90000,
          reason: 'an untouched later date follows the new amount',
        );
      },
    );

    test(
      'pause removes untouched future dates, resume brings them back, cancel is final',
      () async {
        final gymId = await r.recurring.create(
          kind: RecurringKind.bill,
          name: 'Gym',
          amount: const Money(10000),
          frequency: RecurringFrequency.weekly,
          startDate: inDays(1),
        );
        Future<int> gyms() async => (await r.recurring.overview()).occurrences
            .where((o) => o.itemId == gymId)
            .length;
        expect(await gyms(), 9);
        await r.recurring.setStatus(gymId, RecurringStatus.paused);
        expect(await gyms(), 0);
        expect(
          (await r.recurring.overview()).items
              .firstWhere((i) => i.id == gymId)
              .nextDue,
          isNull,
        );
        await r.recurring.setStatus(gymId, RecurringStatus.active);
        expect(await gyms(), 9);
        await r.recurring.setStatus(gymId, RecurringStatus.cancelled);
        expect(await gyms(), 0);
        await expectLater(
          r.recurring.setStatus(gymId, RecurringStatus.active),
          throwsA(_failure(DataFailureCode.conflict)),
        );
        await expectLater(
          r.recurring.update(
            id: gymId,
            name: 'Gym',
            amount: const Money(1),
            frequency: RecurringFrequency.weekly,
            startDate: inDays(1),
          ),
          throwsA(_failure(DataFailureCode.conflict)),
        );
      },
    );

    test('another user sees none of it and cannot change or pay it', () async {
      final overview = await b.recurring.overview();
      expect(overview.items, isEmpty);
      expect(overview.occurrences, isEmpty);
      final occ = await occurrenceOf(rentId);
      await expectLater(
        b.recurring.setSkipped(occ.id, skipped: true),
        throwsA(isA<DataFailure>()),
      );
      await expectLater(
        b.recurring.update(
          id: rentId,
          name: 'Mine',
          amount: const Money(1),
          frequency: RecurringFrequency.monthly,
          startDate: today,
        ),
        throwsA(isA<DataFailure>()),
      );
      await expectLater(
        b.recurring.recordPayment(
          operationId: _uuid.v4(),
          occurrenceId: occ.id,
          accountId: (await b.accounts.list()).first.id,
          amount: const Money(1),
          date: DateTime.now(),
        ),
        throwsA(isA<DataFailure>()),
      );
    });

    test(
      'while deletion is pending schedules are readable but nothing can be changed or paid',
      () async {
        await r.profile.requestDeletion();
        expect((await r.recurring.overview()).items, isNotEmpty);
        final occ = (await r.recurring.overview()).occurrences.lastWhere(
          (o) => o.itemId == rentId,
        );
        await expectLater(
          r.recurring.create(
            kind: RecurringKind.bill,
            name: 'Blocked',
            amount: const Money(1),
            frequency: RecurringFrequency.monthly,
            startDate: today,
          ),
          throwsA(_failure(DataFailureCode.readOnly)),
        );
        await expectLater(
          r.recurring.setSkipped(occ.id, skipped: true),
          throwsA(_failure(DataFailureCode.readOnly)),
        );
        await expectLater(
          r.recurring.setStatus(rentId, RecurringStatus.paused),
          throwsA(_failure(DataFailureCode.readOnly)),
        );
        await expectLater(
          r.recurring.recordPayment(
            operationId: _uuid.v4(),
            occurrenceId: occ.id,
            accountId: wallet.id,
            amount: const Money(1),
            date: DateTime.now(),
          ),
          throwsA(_failure(DataFailureCode.readOnly)),
        );
      },
    );
  });

  group('savings goals against the real database', () {
    final g = _Session('goals');
    late Account bank;
    late Account savings;
    late String phoneId;
    late String transferTxId;
    late String transferId;
    final kigali = DateTime.now().toUtc().add(const Duration(hours: 2));
    final today = DateTime(kigali.year, kigali.month, kigali.day);

    Future<SavingsGoal> goal(String id) async =>
        (await g.goals.overview()).goals.firstWhere((x) => x.id == id);

    test(
      'a new goal starts empty; saving is a plan and changes no balance',
      () async {
        await g.auth.signUp(
          email: g.email,
          password: _password,
          fullName: 'Goals User',
        );
        await g.profile.completeOnboarding();
        await g.accounts.create(
          name: 'Bank',
          type: AccountType.bank,
          openingBalance: const Money(500000),
        );
        await g.accounts.create(
          name: 'Savings',
          type: AccountType.bank,
          openingBalance: const Money(0),
        );
        bank = await g.account('Bank');
        savings = await g.account('Savings');

        expect((await g.goals.overview()).goals, isEmpty);
        phoneId = await g.goals.create(
          name: 'Phone',
          target: const Money(300000),
          targetDate: DateTime(today.year, today.month, today.day + 90),
        );
        final fresh = await goal(phoneId);
        expect(fresh.saved, const Money(0));
        expect(fresh.remaining, const Money(300000));
        expect(fresh.monthlyNeeded, const Money(101459));

        await g.goals.addContribution(
          operationId: _uuid.v4(),
          goalId: phoneId,
          kind: ContributionKind.contribution,
          amount: const Money(100000),
          date: today,
          note: 'first',
        );
        expect((await goal(phoneId)).saved, const Money(100000));
        expect((await g.account('Bank')).balance, const Money(500000));
        expect((await g.account('Savings')).balance, const Money(0));
      },
    );

    test('a retried contribution counts once', () async {
      final op = _uuid.v4();
      for (var i = 0; i < 2; i++) {
        await g.goals.addContribution(
          operationId: op,
          goalId: phoneId,
          kind: ContributionKind.contribution,
          amount: const Money(20000),
          date: today,
        );
      }
      expect((await goal(phoneId)).saved, const Money(120000));
      await expectLater(
        g.goals.addContribution(
          operationId: op,
          goalId: phoneId,
          kind: ContributionKind.contribution,
          amount: const Money(25000),
          date: today,
        ),
        throwsA(_failure(DataFailureCode.idempotencyReused)),
      );
    });

    test('a withdrawal cannot exceed what is saved', () async {
      await expectLater(
        g.goals.addContribution(
          operationId: _uuid.v4(),
          goalId: phoneId,
          kind: ContributionKind.withdrawal,
          amount: const Money(500000),
          date: today,
        ),
        throwsA(_failure(DataFailureCode.validation)),
      );
      await g.goals.addContribution(
        operationId: _uuid.v4(),
        goalId: phoneId,
        kind: ContributionKind.withdrawal,
        amount: const Money(20000),
        date: today,
      );
      expect((await goal(phoneId)).saved, const Money(100000));
      final history = await g.goals.contributions(phoneId);
      expect(history, hasLength(3));
      expect(history.first.kind, ContributionKind.withdrawal);
    });

    test(
      'a contribution can be based on a transfer, once, and stops counting if '
      'the transfer is reversed',
      () async {
        await g.tx.transfer(
          operationId: _uuid.v4(),
          fromAccountId: bank.id,
          toAccountId: savings.id,
          amount: const Money(80000),
          date: DateTime.now(),
        );
        final inn = (await g.tx.page(
          accountId: savings.id,
          limit: 5,
        )).entries.firstWhere((e) => e.type == TransactionType.transferIn);
        transferTxId = inn.id;
        transferId = inn.transferId!;

        final linkable = await g.goals.linkableTransfers(phoneId);
        expect(linkable.map((t) => t.transactionId), contains(transferTxId));
        expect(
          linkable.firstWhere((t) => t.transactionId == transferTxId).available,
          const Money(80000),
        );

        await g.goals.addContribution(
          operationId: _uuid.v4(),
          goalId: phoneId,
          kind: ContributionKind.contribution,
          amount: const Money(50000),
          date: today,
          transactionId: transferTxId,
        );
        expect((await goal(phoneId)).saved, const Money(150000));
        // Only 30,000 of the transfer is left.
        await expectLater(
          g.goals.addContribution(
            operationId: _uuid.v4(),
            goalId: phoneId,
            kind: ContributionKind.contribution,
            amount: const Money(40000),
            date: today,
            transactionId: transferTxId,
          ),
          throwsA(_failure(DataFailureCode.validation)),
        );

        await g.tx.reverseTransfer(
          operationId: _uuid.v4(),
          transferId: transferId,
          reason: 'wrong account',
        );
        expect((await goal(phoneId)).saved, const Money(100000));
        final history = await g.goals.contributions(phoneId);
        expect(history.where((c) => !c.counts), hasLength(1));
      },
    );

    test('archived goals take no changes and can be brought back', () async {
      await g.goals.setArchived(phoneId, archived: true);
      expect((await goal(phoneId)).isArchived, isTrue);
      await expectLater(
        g.goals.addContribution(
          operationId: _uuid.v4(),
          goalId: phoneId,
          kind: ContributionKind.contribution,
          amount: const Money(1000),
          date: today,
        ),
        throwsA(_failure(DataFailureCode.conflict)),
      );
      await g.goals.setArchived(phoneId, archived: false);
      await g.goals.update(
        id: phoneId,
        name: 'New phone',
        target: const Money(250000),
      );
      final g2 = await goal(phoneId);
      expect(g2.name, 'New phone');
      expect(g2.targetDate, isNull);
    });

    test('a goal whose target is reached is complete', () async {
      await g.goals.addContribution(
        operationId: _uuid.v4(),
        goalId: phoneId,
        kind: ContributionKind.contribution,
        amount: const Money(150000),
        date: today,
      );
      final done = await goal(phoneId);
      expect(done.isComplete, isTrue);
      expect(done.remaining, const Money(0));
    });

    test('another user cannot see or change these goals', () async {
      final other = _Session('goals-other');
      await other.auth.signUp(
        email: other.email,
        password: _password,
        fullName: 'Other',
      );
      await other.profile.completeOnboarding();
      expect((await other.goals.overview()).goals, isEmpty);
      await expectLater(
        other.goals.addContribution(
          operationId: _uuid.v4(),
          goalId: phoneId,
          kind: ContributionKind.contribution,
          amount: const Money(1000),
          date: today,
        ),
        throwsA(_failure(DataFailureCode.notFound)),
      );
    });

    test('goals are read-only once account deletion is requested', () async {
      await g.profile.requestDeletion();
      await expectLater(
        g.goals.create(name: 'Late', target: const Money(1000)),
        throwsA(_failure(DataFailureCode.readOnly)),
      );
      await expectLater(
        g.goals.addContribution(
          operationId: _uuid.v4(),
          goalId: phoneId,
          kind: ContributionKind.withdrawal,
          amount: const Money(1000),
          date: today,
        ),
        throwsA(_failure(DataFailureCode.readOnly)),
      );
      expect((await g.goals.overview()).goals, isNotEmpty);
    });
  });

  group('debts against the real database', () {
    final g = _Session('debts');
    late Account bank;
    late String loanId;
    late String friendId;
    final kigali = DateTime.now().toUtc().add(const Duration(hours: 2));
    final today = DateTime(kigali.year, kigali.month, kigali.day);

    Future<Debt> debt(String id) async =>
        (await g.debts.overview()).debts.firstWhere((x) => x.id == id);

    Future<void> pay(
      String id, {
      int principal = 0,
      int interest = 0,
      int fee = 0,
      String? op,
    }) => g.debts.recordPayment(
      operationId: op ?? _uuid.v4(),
      debtId: id,
      accountId: bank.id,
      principal: Money(principal),
      interest: Money(interest),
      fee: Money(fee),
      date: today,
    );

    test('a new debt starts at its balance and posts nothing', () async {
      await g.auth.signUp(
        email: g.email,
        password: _password,
        fullName: 'Debts User',
      );
      await g.profile.completeOnboarding();
      await g.accounts.create(
        name: 'Bank',
        type: AccountType.bank,
        openingBalance: const Money(500000),
      );
      bank = await g.account('Bank');

      expect((await g.debts.overview()).debts, isEmpty);
      loanId = await g.debts.create(
        name: 'Bank loan',
        creditor: 'Equity Bank',
        startingBalance: const Money(300000),
        minimumPayment: const Money(30000),
        dueDay: 5,
      );
      friendId = await g.debts.create(
        name: 'Friend',
        startingBalance: const Money(20000),
      );
      final d = await debt(loanId);
      expect(d.balance, const Money(300000));
      expect(d.creditor, 'Equity Bank');
      expect(d.nextDueDate, isNotNull);
      expect(d.isPaidOff, isFalse);
      expect((await g.account('Bank')).balance, const Money(500000));
    });

    test('a payment is one expense; only principal lowers the debt', () async {
      await pay(loanId, principal: 40000, interest: 8000, fee: 2000);
      final d = await debt(loanId);
      expect(d.balance, const Money(260000));
      expect(d.interestPaid, const Money(8000));
      expect(d.feesPaid, const Money(2000));
      expect((await g.account('Bank')).balance, const Money(450000));
      final history = await g.debts.payments(loanId);
      expect(history.single.total, const Money(50000));
      expect(history.single.principal, const Money(40000));
    });

    test('a retried payment counts once', () async {
      final op = _uuid.v4();
      await pay(loanId, principal: 10000, op: op);
      await pay(loanId, principal: 10000, op: op);
      expect((await debt(loanId)).balance, const Money(250000));
      expect((await g.account('Bank')).balance, const Money(440000));
      await expectLater(
        pay(loanId, principal: 12000, op: op),
        throwsA(_failure(DataFailureCode.idempotencyReused)),
      );
    });

    test(
      'principal cannot exceed what is owed; interest alone is fine',
      () async {
        await expectLater(
          pay(loanId, principal: 250001),
          throwsA(_failure(DataFailureCode.validation)),
        );
        await pay(loanId, interest: 3000);
        expect((await debt(loanId)).balance, const Money(250000));
        await expectLater(
          pay(loanId),
          throwsA(_failure(DataFailureCode.validation)),
        );
      },
    );

    test('paying it off, and reversing the payment reopens it', () async {
      await pay(friendId, principal: 20000);
      expect((await debt(friendId)).isPaidOff, isTrue);
      final entry = (await g.tx.page(accountId: bank.id, limit: 5)).entries
          .firstWhere(
            (e) =>
                e.type == TransactionType.expense &&
                e.signedAmount == const Money(-20000),
          );
      expect(entry.signedAmount, const Money(-20000));
      await g.tx.reverse(
        operationId: _uuid.v4(),
        transactionId: entry.id,
        reason: 'by mistake',
      );
      final d = await debt(friendId);
      expect(d.balance, const Money(20000));
      expect(d.isPaidOff, isFalse);
      expect(
        (await g.debts.payments(friendId)).where((p) => !p.counts),
        hasLength(1),
      );
    });

    test('editing and archiving', () async {
      await expectLater(
        g.debts.update(
          id: loanId,
          name: 'Loan',
          startingBalance: const Money(10000),
        ),
        throwsA(_failure(DataFailureCode.validation)),
      );
      await g.debts.update(
        id: loanId,
        name: 'Loan',
        startingBalance: const Money(350000),
      );
      expect((await debt(loanId)).balance, const Money(300000));
      await g.debts.setArchived(friendId, archived: true);
      expect((await debt(friendId)).isArchived, isTrue);
      await expectLater(
        pay(friendId, principal: 1000),
        throwsA(_failure(DataFailureCode.conflict)),
      );
      await g.debts.setArchived(friendId, archived: false);
      await pay(friendId, principal: 1000);
    });

    test('another user cannot see or pay these debts', () async {
      final other = _Session('debts-other');
      await other.auth.signUp(
        email: other.email,
        password: _password,
        fullName: 'Other',
      );
      await other.profile.completeOnboarding();
      await other.accounts.create(
        name: 'Wallet',
        type: AccountType.cash,
        openingBalance: const Money(10000),
      );
      final wallet = await other.account('Wallet');
      expect((await other.debts.overview()).debts, isEmpty);
      await expectLater(
        other.debts.recordPayment(
          operationId: _uuid.v4(),
          debtId: loanId,
          accountId: wallet.id,
          principal: const Money(1000),
          interest: const Money(0),
          fee: const Money(0),
          date: today,
        ),
        throwsA(_failure(DataFailureCode.notFound)),
      );
    });

    test('debts are read-only once account deletion is requested', () async {
      await g.profile.requestDeletion();
      await expectLater(
        g.debts.create(name: 'Late', startingBalance: const Money(1000)),
        throwsA(_failure(DataFailureCode.readOnly)),
      );
      await expectLater(
        pay(loanId, principal: 1000),
        throwsA(_failure(DataFailureCode.readOnly)),
      );
      expect((await g.debts.overview()).debts, isNotEmpty);
    });
  });

  group('reminders against the real database', () {
    final g = _Session('reminders');
    late Category housing;
    final kigali = DateTime.now().toUtc().add(const Duration(hours: 2));
    final today = DateTime(kigali.year, kigali.month, kigali.day);
    DateTime inDays(int n) => DateTime(today.year, today.month, today.day + n);

    test('bills, debts and goals coming up each get one reminder', () async {
      await g.auth.signUp(
        email: g.email,
        password: _password,
        fullName: 'Reminders User',
      );
      await g.profile.completeOnboarding();
      housing = (await g.tx.categories()).firstWhere(
        (c) => c.kind == CategoryKind.expense,
      );
      expect((await g.notifications.inbox()).items, isEmpty);
      expect((await g.notifications.preferences()).leadDays, 3);

      await g.recurring.create(
        kind: RecurringKind.bill,
        name: 'Rent',
        amount: const Money(80000),
        frequency: RecurringFrequency.monthly,
        startDate: inDays(2),
        categoryId: housing.id,
      );
      await g.recurring.create(
        kind: RecurringKind.bill,
        name: 'Far away',
        amount: const Money(1000),
        frequency: RecurringFrequency.monthly,
        startDate: inDays(10),
        categoryId: housing.id,
      );
      await g.debts.create(
        name: 'Bank loan',
        startingBalance: const Money(300000),
        minimumPayment: const Money(30000),
        dueDay: inDays(2).day,
      );
      await g.goals.create(
        name: 'Phone',
        target: const Money(300000),
        targetDate: inDays(2),
      );

      expect(await g.notifications.generate(), 3);
      final inbox = await g.notifications.inbox();
      expect(inbox.unread, 3);
      expect(inbox.items.map((n) => n.kind).toSet(), {
        NotificationKind.billDue,
        NotificationKind.debtDue,
        NotificationKind.goalDue,
      });
      expect(
        inbox.items.map((n) => n.title),
        contains('Rent is due in 2 days'),
      );
    });

    test('asking again creates nothing new', () async {
      expect(await g.notifications.generate(), 0);
      expect((await g.notifications.inbox()).items, hasLength(3));
    });

    test('reminders can be marked read, one or all', () async {
      final first = (await g.notifications.inbox()).items.first;
      await g.notifications.markRead(first.id);
      expect((await g.notifications.inbox()).unread, 2);
      await g.notifications.markAllRead();
      expect((await g.notifications.inbox()).unread, 0);
      expect(await g.notifications.generate(), 0);
      await expectLater(
        g.notifications.markRead(_uuid.v4()),
        throwsA(_failure(DataFailureCode.notFound)),
      );
    });

    test('preferences are saved and decide what is created', () async {
      await expectLater(
        g.notifications.savePreferences(
          const NotificationPreferences(leadDays: 15),
        ),
        throwsA(_failure(DataFailureCode.validation)),
      );
      await expectLater(
        g.notifications.savePreferences(
          const NotificationPreferences(
            quietHoursEnabled: true,
            quietStart: '08:00',
            quietEnd: '08:00',
          ),
        ),
        throwsA(_failure(DataFailureCode.validation)),
      );
      await g.notifications.savePreferences(
        const NotificationPreferences(
          billsEnabled: false,
          leadDays: 5,
          quietHoursEnabled: true,
          quietStart: '22:30',
          quietEnd: '06:15',
        ),
      );
      final saved = await g.notifications.preferences();
      expect(saved.billsEnabled, isFalse);
      expect(saved.leadDays, 5);
      expect(saved.quietStart, '22:30');
      expect(saved.quietEnd, '06:15');

      await g.recurring.create(
        kind: RecurringKind.bill,
        name: 'Water',
        amount: const Money(5000),
        frequency: RecurringFrequency.monthly,
        startDate: inDays(4),
        categoryId: housing.id,
      );
      expect(await g.notifications.generate(), 0);
      await g.notifications.savePreferences(saved.copyWith(billsEnabled: true));
      expect(await g.notifications.generate(), 1);
    });

    test('another user sees none of it', () async {
      final other = _Session('reminders-other');
      await other.auth.signUp(
        email: other.email,
        password: _password,
        fullName: 'Other',
      );
      await other.profile.completeOnboarding();
      expect((await other.notifications.inbox()).items, isEmpty);
      expect(await other.notifications.generate(), 0);
      expect((await other.notifications.preferences()).leadDays, 3);
      await expectLater(
        other.notifications.markRead(
          (await g.notifications.inbox()).items.first.id,
        ),
        throwsA(_failure(DataFailureCode.notFound)),
      );
    });

    test('while deletion is pending reminders are readable only', () async {
      await g.profile.requestDeletion();
      expect(await g.notifications.generate(), 0);
      expect((await g.notifications.inbox()).items, isNotEmpty);
      await expectLater(
        g.notifications.savePreferences(const NotificationPreferences()),
        throwsA(_failure(DataFailureCode.readOnly)),
      );
    });
  });

  group('budget and income reminders against the real database', () {
    final b = _Session('budget-reminders');
    late Account wallet;
    late Category food;
    late Category salary;
    final kigali = DateTime.now().toUtc().add(const Duration(hours: 2));
    final month = DateTime(kigali.year, kigali.month);

    test(
      'a budget at 80% and then over its plan each get one reminder',
      () async {
        await b.auth.signUp(
          email: b.email,
          password: _password,
          fullName: 'Budget Reminders',
        );
        await b.profile.completeOnboarding();
        await b.accounts.create(
          name: 'Wallet',
          type: AccountType.cash,
          openingBalance: const Money(0),
        );
        wallet = await b.account('Wallet');
        final cats = await b.tx.categories();
        food = cats.firstWhere((x) => x.kind == CategoryKind.expense);
        salary = cats.firstWhere((x) => x.kind == CategoryKind.income);
        await _post(
          b,
          wallet,
          100000,
          TransactionType.income,
          categoryId: salary.id,
        );
        await b.budgets.setAllocation(
          month: month,
          categoryId: food.id,
          amount: const Money(50000),
        );
        await _post(
          b,
          wallet,
          39000,
          TransactionType.expense,
          categoryId: food.id,
        );
        expect(await b.notifications.generate(), 0);

        await _post(
          b,
          wallet,
          1000,
          TransactionType.expense,
          categoryId: food.id,
        );
        expect(await b.notifications.generate(), 1);
        expect(await b.notifications.generate(), 0);
        var titles = (await b.notifications.inbox()).items.map((n) => n.title);
        expect(titles.single, endsWith('has used 80% of its plan'));

        await _post(
          b,
          wallet,
          10001,
          TransactionType.expense,
          categoryId: food.id,
        );
        expect(await b.notifications.generate(), 1);
        titles = (await b.notifications.inbox()).items.map((n) => n.title);
        expect(titles, contains(endsWith('is over its plan')));
      },
    );

    test(
      'an expected income gets a forecast reminder, not a receipt',
      () async {
        await b.recurring.create(
          kind: RecurringKind.income,
          name: 'Consulting',
          amount: const Money(70000),
          frequency: RecurringFrequency.monthly,
          startDate: DateTime(kigali.year, kigali.month, kigali.day + 2),
          categoryId: salary.id,
        );
        expect(await b.notifications.generate(), 1);
        final n = (await b.notifications.inbox()).items.firstWhere(
          (x) => x.kind == NotificationKind.incomeDue,
        );
        expect(n.title, 'Consulting is expected in 2 days');
        expect(n.body, contains('forecast, not money received'));
        expect((await b.budgets.status(month)).receivedIncome.amount, 100000);
      },
    );

    test('the budget and income switches stop new reminders', () async {
      var prefs = await b.notifications.preferences();
      expect(prefs.budgetsEnabled, isTrue);
      expect(prefs.incomeEnabled, isTrue);
      await b.notifications.savePreferences(
        prefs.copyWith(budgetsEnabled: false, incomeEnabled: false),
      );
      prefs = await b.notifications.preferences();
      expect(prefs.budgetsEnabled, isFalse);
      expect(prefs.incomeEnabled, isFalse);
      await b.recurring.create(
        kind: RecurringKind.income,
        name: 'Gift',
        amount: const Money(5000),
        frequency: RecurringFrequency.monthly,
        startDate: DateTime(kigali.year, kigali.month, kigali.day + 1),
        categoryId: salary.id,
      );
      expect(await b.notifications.generate(), 0);
    });
  });

  group('detected transactions against the real database', () {
    final d = _Session('detected');

    test(
      'with the feature off nothing is listed and nothing can be decided',
      () async {
        await d.auth.signUp(
          email: d.email,
          password: _password,
          fullName: 'Detected User',
        );
        await d.profile.completeOnboarding();
        await d.accounts.create(
          name: 'Wallet',
          type: AccountType.cash,
          openingBalance: const Money(1000),
        );
        final wallet = await d.account('Wallet');
        for (final s in DetectionStatus.values) {
          expect(await d.detections.list(s), isEmpty);
        }
        await expectLater(
          d.detections.confirm(
            id: _uuid.v4(),
            operationId: _uuid.v4(),
            accountId: wallet.id,
          ),
          throwsA(_failure(DataFailureCode.notFound)),
        );
        await expectLater(
          d.detections.dismiss(_uuid.v4()),
          throwsA(_failure(DataFailureCode.notFound)),
        );
        expect((await d.accounts.list()).single.balance.amount, 1000);
      },
    );
  });

  group('reports against the real database', () {
    final g = _Session('reports');
    late Account bank;
    late Category food;
    late Category transport;
    late Category salary;
    final kigali = DateTime.now().toUtc().add(const Duration(hours: 2));
    final month = DateTime(kigali.year, kigali.month);
    final lastMonth = DateTime(kigali.year, kigali.month - 1);
    final inLastMonth = DateTime.utc(kigali.year, kigali.month - 1, 12, 10);

    Future<String> idOf(String note) async => (await g.tx.page(
      accountId: bank.id,
      limit: 50,
    )).entries.firstWhere((e) => e.description == note).id;

    test('an empty month is all zero, with no lines', () async {
      await g.auth.signUp(
        email: g.email,
        password: _password,
        fullName: 'Reports User',
      );
      await g.profile.completeOnboarding();
      await g.accounts.create(
        name: 'Bank',
        type: AccountType.bank,
        openingBalance: const Money(100000),
      );
      bank = await g.account('Bank');
      final cats = await g.tx.categories();
      food = cats.firstWhere((x) => x.kind == CategoryKind.expense);
      transport = cats.lastWhere((x) => x.kind == CategoryKind.expense);
      salary = cats.firstWhere((x) => x.kind == CategoryKind.income);

      final r = await g.reports.month(month);
      expect(r.income.amount, 0);
      expect(r.spent.amount, 0);
      expect(r.spending, isEmpty);
      expect(r.incomeSources, isEmpty);
      expect(r.isEmpty, isTrue);
    });

    test(
      'income and spending are grouped by category, largest first',
      () async {
        await _post(
          g,
          bank,
          200000,
          TransactionType.income,
          note: 'Pay',
          categoryId: salary.id,
        );
        await _post(
          g,
          bank,
          30000,
          TransactionType.expense,
          note: 'Market',
          categoryId: food.id,
        );
        await _post(
          g,
          bank,
          20000,
          TransactionType.expense,
          note: 'Shop',
          categoryId: food.id,
        );
        await _post(
          g,
          bank,
          15000,
          TransactionType.expense,
          note: 'Bus',
          categoryId: transport.id,
        );
        await _post(g, bank, 5000, TransactionType.expense, note: 'Mystery');
        await _post(g, bank, 4000, TransactionType.refund, note: 'Refund');
        await g.tx.setCategory(
          transactionId: await idOf('Refund'),
          categoryId: food.id,
        );

        final r = await g.reports.month(month);
        expect(r.income.amount, 200000);
        expect(r.spent.amount, 66000);
        expect(r.net.amount, 134000);
        expect(r.spending.map((l) => l.amount.amount), [46000, 15000, 5000]);
        expect(r.spending.first.categoryId, food.id);
        expect(r.spending.first.entryCount, 3);
        expect(r.spending.last.categoryId, isNull);
        expect(r.spending.last.displayName, 'Uncategorised');
        expect(r.incomeSources.single.categoryId, salary.id);
      },
    );

    test('every line drills down to entries that add up to it', () async {
      final r = await g.reports.month(month);
      for (final line in r.spending) {
        final e = await g.reports.entries(
          month: month,
          kind: ReportKind.spending,
          categoryId: line.categoryId,
        );
        expect(e.total, line.amount, reason: line.displayName);
        expect(e.entryCount, line.entryCount);
        expect(
          e.items.fold<int>(0, (a, i) => a + i.amount.amount),
          line.amount.amount,
        );
      }
      final foodEntries = await g.reports.entries(
        month: month,
        kind: ReportKind.spending,
        categoryId: food.id,
      );
      expect(
        foodEntries.items.map((i) => i.description),
        containsAll(['Market', 'Shop', 'Refund']),
      );
      expect(
        foodEntries.items
            .firstWhere((i) => i.description == 'Refund')
            .amount
            .amount,
        -4000,
      );
      expect(foodEntries.items.first.accountName, 'Bank');
      expect(foodEntries.items.first.accountId, bank.id);
    });

    test('the report matches the budget screen', () async {
      final r = await g.reports.month(month);
      final s = await g.budgets.status(month);
      expect(r.spent, s.totalSpent);
      expect(r.income, s.receivedIncome);
    });

    test(
      'a transfer between own accounts is neither income nor spending',
      () async {
        await g.accounts.create(
          name: 'Cash',
          type: AccountType.cash,
          openingBalance: Money.zero,
        );
        final cash = await g.account('Cash');
        await g.tx.transfer(
          operationId: _uuid.v4(),
          fromAccountId: bank.id,
          toAccountId: cash.id,
          amount: const Money(10000),
          date: DateTime.now(),
        );
        final r = await g.reports.month(month);
        expect(r.spent.amount, 66000);
        expect(r.income.amount, 200000);
      },
    );

    test('a reversal counts in the month of the entry it reverses', () async {
      await _post(
        g,
        bank,
        12000,
        TransactionType.expense,
        note: 'Old shop',
        date: inLastMonth,
        categoryId: food.id,
      );
      expect((await g.reports.month(lastMonth)).spent.amount, 12000);
      expect((await g.reports.month(month)).previousSpent.amount, 12000);
      await g.tx.reverse(
        operationId: _uuid.v4(),
        transactionId: await idOf('Old shop'),
        reason: 'wrong',
      );
      expect((await g.reports.month(lastMonth)).spent.amount, 0);
      expect((await g.reports.month(month)).spent.amount, 66000);
      final e = await g.reports.entries(
        month: lastMonth,
        kind: ReportKind.spending,
        categoryId: food.id,
      );
      expect(e.total.amount, 0);
      expect(e.entryCount, 2);
    });

    test('recategorising moves the money between lines', () async {
      await g.tx.setCategory(
        transactionId: await idOf('Mystery'),
        categoryId: transport.id,
      );
      final r = await g.reports.month(month);
      expect(r.spending.map((l) => l.categoryId), [food.id, transport.id]);
      expect(r.spending.last.amount.amount, 20000);
      expect(r.spent.amount, 66000);
    });

    test('the trend has one point per month, oldest first', () async {
      final t = await g.reports.trend(3);
      expect(t, hasLength(3));
      expect(t.last.month, month);
      expect(t.first.month, DateTime(kigali.year, kigali.month - 2));
      expect(t.last.spent.amount, 66000);
      expect(t.last.income.amount, 200000);
      expect(t.first.spent.amount, 0);
    });

    test('bad requests are refused', () async {
      await expectLater(
        g.reports.trend(0),
        throwsA(_failure(DataFailureCode.validation)),
      );
      await expectLater(
        g.reports.trend(25),
        throwsA(_failure(DataFailureCode.validation)),
      );
    });

    test('another user sees none of it', () async {
      final o = _Session('reports-other');
      await o.auth.signUp(
        email: o.email,
        password: _password,
        fullName: 'Other User',
      );
      await o.profile.completeOnboarding();
      final r = await o.reports.month(month);
      expect(r.isEmpty, isTrue);
      final e = await o.reports.entries(
        month: month,
        kind: ReportKind.spending,
        categoryId: food.id,
      );
      expect(e.total.amount, 0);
      expect(e.items, isEmpty);
    });

    test('reports keep working while account deletion is pending', () async {
      await g.profile.requestDeletion();
      final r = await g.reports.month(month);
      expect(r.spent.amount, 66000);
      expect(
        (await g.reports.entries(
          month: month,
          kind: ReportKind.spending,
          categoryId: food.id,
        )).total.amount,
        46000,
      );
    });
  });

  group('push tokens against the real database', () {
    final a = _Session('push-a');
    final b = _Session('push-b');
    const token = 'integration-token-aaaaaaaaaaaaaaaaaaaa';

    test(
      'a phone registers, repeats are harmless, bad tokens are refused',
      () async {
        await a.auth.signUp(
          email: a.email,
          password: _password,
          fullName: 'Push A',
        );
        await a.push.register(token);
        await a.push.register(token);
        await expectLater(
          a.push.register('short'),
          throwsA(_failure(DataFailureCode.validation)),
        );
      },
    );

    test('tokens cannot be read or written directly', () async {
      await expectLater(
        a.client.from('device_tokens').select(),
        throwsA(isA<PostgrestException>()),
      );
      await expectLater(
        a.client.from('push_deliveries').select(),
        throwsA(isA<PostgrestException>()),
      );
      await expectLater(
        a.client.from('device_tokens').insert({
          'user_id': a.client.auth.currentUser!.id,
          'token': 'integration-token-direct-bbbbbbbbbbbb',
          'platform': 'android',
        }),
        throwsA(isA<PostgrestException>()),
      );
    });

    test('a phone can move to another person and be removed', () async {
      await b.auth.signUp(
        email: b.email,
        password: _password,
        fullName: 'Push B',
      );
      await b.push.register(token);
      await b.push.unregister(token);
      // Removing something that is not there is fine.
      await b.push.unregister(token);
      await a.push.unregister(token);
    });
  });

  group('AI suggestions against the real database', () {
    final g = _Session('ai');
    late Account bank;
    late Category food;
    late Category transport;

    Future<LedgerEntry> entry(String note, {int? amount}) async =>
        (await g.tx.page(accountId: bank.id, limit: 50)).entries.firstWhere(
          (e) =>
              e.description == note &&
              (amount == null || e.amount.amount == amount),
        );

    test('nothing is suggested without history', () async {
      await g.auth.signUp(
        email: g.email,
        password: _password,
        fullName: 'AI User',
      );
      await g.profile.completeOnboarding();
      await g.accounts.create(
        name: 'Bank',
        type: AccountType.bank,
        openingBalance: const Money(500000),
      );
      bank = await g.account('Bank');
      final cats = await g.tx.categories();
      food = cats.firstWhere((x) => x.kind == CategoryKind.expense);
      transport = cats.lastWhere((x) => x.kind == CategoryKind.expense);

      await _post(g, bank, 1000, TransactionType.expense, note: 'Market');
      expect(await g.ai.findSuggestions(), 0);
      expect(await g.ai.suggestions(SuggestionStatus.pending), isEmpty);
    });

    test('earlier categorising leads to a suggestion with its reason', () async {
      for (var i = 0; i < 3; i++) {
        await _post(
          g,
          bank,
          2000 + i,
          TransactionType.expense,
          note: 'Market',
          categoryId: food.id,
        );
      }
      await _post(g, bank, 6000, TransactionType.expense, note: 'Market');
      // The very first Market entry (1,000) is still uncategorised, so it is a candidate too.
      expect(await g.ai.findSuggestions(), 2);
      final pending = await g.ai.suggestions(SuggestionStatus.pending);
      expect(pending, hasLength(2));
      final s = pending.firstWhere((x) => x.entry.amount.amount == 6000);
      expect(s.suggestedCategoryId, food.id);
      expect(s.confidence, inInclusiveRange(60, 80));
      expect(s.reason, contains('Market'));
      expect(s.evidenceCount, greaterThanOrEqualTo(3));
      expect(s.isStale, isFalse);
      expect(s.status, SuggestionStatus.pending);
    });

    test('asking again creates nothing, and nothing has changed yet', () async {
      expect(await g.ai.findSuggestions(), 0);
      expect((await entry('Market', amount: 6000)).categoryId, isNull);
      expect(
        (await g.account('Bank')).balance,
        const Money(500000 - 1000 - 6000 - 2000 - 2001 - 2002),
      );
    });

    test('approving sets the category, and only then', () async {
      final s = (await g.ai.suggestions(
        SuggestionStatus.pending,
      )).firstWhere((x) => x.entry.amount.amount == 6000);
      expect(
        await g.ai.decide(suggestionId: s.id, approve: true),
        DecisionResult.approved,
      );
      expect((await entry('Market', amount: 6000)).categoryId, food.id);
      final approved = await g.ai.suggestions(SuggestionStatus.approved);
      expect(approved.single.appliedCategoryName, food.name);
      expect(
        (await g.reports.month(
          DateTime.now(),
        )).spending.any((l) => l.categoryId == food.id),
        isTrue,
      );
      await expectLater(
        g.ai.decide(suggestionId: s.id, approve: true),
        throwsA(_failure(DataFailureCode.conflict)),
      );
    });

    test('a different category can be chosen instead', () async {
      final s = (await g.ai.suggestions(SuggestionStatus.pending)).single;
      expect(
        await g.ai.decide(
          suggestionId: s.id,
          approve: true,
          categoryId: transport.id,
        ),
        DecisionResult.approved,
      );
      expect((await entry('Market', amount: 1000)).categoryId, transport.id);
    });

    test('dismissing changes nothing and is not offered again', () async {
      await _post(g, bank, 7000, TransactionType.expense, note: 'Market');
      expect(await g.ai.findSuggestions(), 1);
      final s = (await g.ai.suggestions(SuggestionStatus.pending)).single;
      expect(
        await g.ai.decide(suggestionId: s.id, approve: false),
        DecisionResult.dismissed,
      );
      expect((await entry('Market', amount: 7000)).categoryId, isNull);
      expect(await g.ai.findSuggestions(), 0);
      expect(await g.ai.suggestions(SuggestionStatus.dismissed), hasLength(1));
    });

    test('a suggestion for an entry changed since only expires', () async {
      await _post(g, bank, 8000, TransactionType.expense, note: 'Market');
      expect(await g.ai.findSuggestions(), 1);
      final mine = await entry('Market', amount: 8000);
      await g.tx.setCategory(transactionId: mine.id, categoryId: transport.id);
      final s = (await g.ai.suggestions(SuggestionStatus.pending)).single;
      expect(s.isStale, isTrue);
      expect(
        await g.ai.decide(suggestionId: s.id, approve: true),
        DecisionResult.expired,
      );
      expect((await entry('Market', amount: 8000)).categoryId, transport.id);
      expect(await g.ai.suggestions(SuggestionStatus.expired), hasLength(1));
    });

    test(
      'the weekly review reads last week, labels every claim, and changes nothing',
      () async {
        final before = (await g.account('Bank')).balance;
        await _post(
          g,
          bank,
          4000,
          TransactionType.expense,
          note: 'Review shop',
          date: DateTime.now().subtract(const Duration(days: 7)),
        );
        final r = await g.ai.weeklyReview(null);
        expect(r.isLatest, isTrue);
        expect(r.nextWeekStart, isNull);
        expect(r.weekStart.weekday, DateTime.monday);
        expect(r.weekEnd.difference(r.weekStart).inDays, 6);
        final spending = r.findings.firstWhere((f) => f.kind == 'spending');
        expect(spending.label, FindingLabel.actual);
        expect(spending.amount, const Money(4000));
        expect(spending.text, startsWith('You spent RWF 4,000 this week.'));
        expect(spending.evidence.count, 1);
        for (final f in r.findings) {
          if (f.label != FindingLabel.uncertain) {
            expect(f.evidence.count, greaterThan(0), reason: f.kind);
          }
        }
        expect(r.findings.any((f) => f.kind == 'thin_week'), isTrue);

        final earlier = await g.ai.weeklyReview(r.previousWeekStart);
        expect(earlier.isLatest, isFalse);
        expect(earlier.nextWeekStart, r.weekStart);

        await expectLater(
          g.ai.weeklyReview(DateTime.now()),
          throwsA(_failure(DataFailureCode.validation)),
        );
        expect(
          (await g.account('Bank')).balance,
          before - const Money(4000),
          reason: 'only the entry the test posted moved the balance',
        );
      },
    );

    test('another user sees and can decide nothing of it', () async {
      final o = _Session('ai-other');
      await o.auth.signUp(
        email: o.email,
        password: _password,
        fullName: 'Other AI User',
      );
      await o.profile.completeOnboarding();
      expect(await o.ai.findSuggestions(), 0);
      expect(await o.ai.suggestions(SuggestionStatus.pending), isEmpty);
      expect(await o.ai.suggestions(SuggestionStatus.approved), isEmpty);
      final someone = (await g.ai.suggestions(SuggestionStatus.approved)).first;
      await expectLater(
        o.ai.decide(suggestionId: someone.id, approve: false),
        throwsA(_failure(DataFailureCode.notFound)),
      );
    });

    test(
      'while account deletion is pending, suggestions are read-only',
      () async {
        await _post(g, bank, 9000, TransactionType.expense, note: 'Market');
        await g.profile.requestDeletion();
        expect(await g.ai.suggestions(SuggestionStatus.approved), isNotEmpty);
        await expectLater(
          g.ai.findSuggestions(),
          throwsA(_failure(DataFailureCode.readOnly)),
        );
      },
    );
  });

  group('account deletion lifecycle', () {
    test(
      'request schedules about 30 days out and the account becomes read-only',
      () async {
        final scheduled = await a.profile.requestDeletion();
        final days = scheduled.difference(DateTime.now()).inHours / 24;
        expect(days, inInclusiveRange(29.9, 30.1));
        expect((await a.profile.fetch())!.isDeletionPending, isTrue);
        expect(
          await a.profile.requestDeletion(),
          scheduled,
          reason: 'idempotent',
        );

        await expectLater(
          _post(a, bank, 1, TransactionType.income),
          throwsA(_failure(DataFailureCode.readOnly)),
        );
        await expectLater(
          a.tx.transfer(
            operationId: _uuid.v4(),
            fromAccountId: bank.id,
            toAccountId: cash.id,
            amount: const Money(1),
            date: DateTime.now(),
          ),
          throwsA(_failure(DataFailureCode.readOnly)),
        );
        await expectLater(
          a.accounts.create(
            name: 'Blocked',
            type: AccountType.other,
            openingBalance: Money.zero,
          ),
          throwsA(_failure(DataFailureCode.readOnly)),
        );
        // A reversible entry (not a reversal, transfer leg or already-reversed one), so the
        // read-only rule is what refuses it.
        final any = (await a.tx.page(
          accountId: bank.id,
          limit: 50,
        )).entries.firstWhere((e) => e.canReverse);
        await expectLater(
          a.tx.reverse(
            operationId: _uuid.v4(),
            transactionId: any.id,
            reason: 'blocked',
          ),
          throwsA(_failure(DataFailureCode.readOnly)),
        );
        final unreversed = (await a.tx.page(
          accountId: cash.id,
          limit: 50,
        )).entries.firstWhere((e) => e.canReverseTransfer);
        await expectLater(
          a.tx.reverseTransfer(
            operationId: _uuid.v4(),
            transferId: unreversed.transferId!,
            reason: 'blocked',
          ),
          throwsA(_failure(DataFailureCode.readOnly)),
        );
        await expectLater(
          a.recon.confirm(
            operationId: _uuid.v4(),
            accountId: bank.id,
            observed: const Money(1),
            expectedCalculated: (await a.recon.preview(
              accountId: bank.id,
              observed: const Money(1),
            )).calculated,
          ),
          throwsA(_failure(DataFailureCode.readOnly)),
        );
        expect(
          await a.recon.history(bank.id),
          isA<List<ReconciliationRun>>(),
          reason: 'history stays readable',
        );
        await expectLater(
          a.imports.commit(
            operationId: _uuid.v4(),
            accountId: bank.id,
            fileName: 'pending.csv',
            fileHash: sha256Hex(Uint8List.fromList(utf8.encode('pending'))),
            rows: [
              ImportRow(
                row: 2,
                date: DateTime(2026, 11, 2),
                amount: const Money(10),
                type: ImportRowType.income,
              ),
            ],
            allowPartial: false,
          ),
          throwsA(_failure(DataFailureCode.readOnly)),
        );
        expect(
          await a.imports.history(bank.id),
          isA<List<ImportBatch>>(),
          reason: 'import history stays readable',
        );
        final pendingEngine = OutboxEngine(
          store: InMemoryOutboxStore(),
          transactions: a.tx,
        );
        await pendingEngine.load(a.client.auth.currentUser!.id);
        await pendingEngine.enqueue(
          OutboxItem.post(
            id: _uuid.v4(),
            userId: a.client.auth.currentUser!.id,
            accountId: bank.id,
            amount: const Money(1),
            type: TransactionType.income,
            date: DateTime.now(),
            createdAt: DateTime.now(),
            description: 'queued while pending',
          ),
        );
        final pendingResult = await pendingEngine.sync();
        expect(
          pendingResult.needsReview,
          1,
          reason:
              'refused for the person to decide, not lost and not retried by itself',
        );
        expect(pendingEngine.items.single.message, contains('read-only'));
        // Reading still works.
        expect((await a.accounts.list()), isNotEmpty);
        expect((await a.tx.page(limit: 5)).entries, isNotEmpty);
      },
    );

    test('cancelling restores normal use', () async {
      await a.profile.cancelDeletion();
      expect((await a.profile.fetch())!.isDeletionPending, isFalse);
      await _post(a, bank, 1, TransactionType.income, note: 'back to normal');
    });

    test('cancelling with nothing pending reports it plainly', () async {
      await expectLater(
        a.profile.cancelDeletion(),
        throwsA(isA<ProfileFailure>()),
      );
    });

    test('a client cannot run the purge', () async {
      await expectLater(
        a.client.rpc('purge_deleted_accounts'),
        throwsA(isA<PostgrestException>()),
      );
    });
  });

  group('ledger consistency', () {
    test(
      'every account balance equals opening balance plus the sum of its entries signed amounts',
      () async {
        for (final account in await a.accounts.list()) {
          var sum = 0;
          LedgerCursor? cursor;
          while (true) {
            final page = await a.tx.page(
              accountId: account.id,
              after: cursor,
              limit: 25,
            );
            sum += page.entries.fold(0, (s, e) => s + e.signedAmount.amount);
            if (!page.hasMore) break;
            cursor = page.nextCursor;
          }
          expect(
            account.openingBalance.amount + sum,
            account.balance.amount,
            reason: account.name,
          );
        }
      },
    );
  });
}
