import 'package:finpilot/core/errors/data_failure.dart';
import 'package:finpilot/features/accounts/domain/account.dart';
import 'package:finpilot/features/accounts/domain/accounts_repository.dart';
import 'package:finpilot/features/transactions/domain/ledger.dart';
import 'package:finpilot/features/transactions/domain/transactions_repository.dart';
import 'package:finpilot/shared/money/money.dart';

class _Stored {
  _Stored({
    required this.id,
    required this.accountId,
    required this.type,
    required this.amount,
    required this.date,
    this.description,
    this.categoryId,
    this.reversalOfId,
    this.transferId,
    this.counterpartAccountId,
  });

  final String id;
  final String accountId;
  final TransactionType type;
  final int amount;
  final DateTime date;
  final String? description;
  final String? categoryId;
  final String? reversalOfId;
  final String? transferId;
  final String? counterpartAccountId;
}

class PostCall {
  PostCall(
    this.operationId,
    this.accountId,
    this.amount,
    this.type,
    this.description,
    this.categoryId,
  );

  final String operationId;
  final String accountId;
  final int amount;
  final TransactionType type;
  final String? description;
  final String? categoryId;
}

/// An in-memory stand-in for the database: accounts, ledger entries, idempotent writes, signed amounts,
/// keyset paging. Shared by [FakeAccountsRepository] and [FakeTransactionsRepository].
class FakeLedger {
  final List<
    ({String id, String name, AccountType type, String? provider, int opening})
  >
  _accounts = [];
  final List<_Stored> _entries = [];
  final Map<String, String> _operations = {}; // operationId -> fingerprint
  int _seq = 0;

  // Failure injection and recording for tests.
  DataFailure? nextWriteFailure;
  bool failReads = false;
  final List<PostCall> postCalls = [];
  final List<String> pageRequests = [];
  List<Category> categoryList = const [
    Category(id: 'cat-food', name: 'Food', kind: CategoryKind.expense),
    Category(id: 'cat-salary', name: 'Salary', kind: CategoryKind.income),
  ];

  String addAccount(
    String name, {
    AccountType type = AccountType.bank,
    int opening = 0,
    String? provider,
  }) {
    final id = 'acc-${++_seq}';
    _accounts.add((
      id: id,
      name: name,
      type: type,
      provider: provider,
      opening: opening,
    ));
    return id;
  }

  void archiveAccount(String id) => _accounts.removeWhere((a) => a.id == id);

  /// Adds history directly (bypassing idempotency), newest has the latest [date].
  void seedEntry(
    String accountId,
    TransactionType type,
    int amount,
    DateTime date, {
    String? description,
  }) {
    _entries.add(
      _Stored(
        id: 'tx-${(++_seq).toString().padLeft(6, '0')}',
        accountId: accountId,
        type: type,
        amount: amount,
        date: date,
        description: description,
      ),
    );
  }

  int get entryCount => _entries.length;

  int _effect(_Stored e) {
    switch (e.type) {
      case TransactionType.income:
      case TransactionType.transferIn:
      case TransactionType.refund:
      case TransactionType.interest:
        return e.amount;
      case TransactionType.expense:
      case TransactionType.transferOut:
      case TransactionType.fee:
        return -e.amount;
      case TransactionType.reconciliationAdjustment:
        return e.amount;
      case TransactionType.reversal:
        final original = _entries.firstWhere((o) => o.id == e.reversalOfId);
        return -_effect(original);
    }
  }

  int balanceOf(String accountId) {
    final account = _accounts.firstWhere((a) => a.id == accountId);
    return account.opening +
        _entries
            .where((e) => e.accountId == accountId)
            .fold(0, (s, e) => s + _effect(e));
  }

  void _guardWrite() {
    if (nextWriteFailure != null) {
      final failure = nextWriteFailure!;
      nextWriteFailure = null;
      throw failure;
    }
  }

  /// Returns true if this is a replay of an identical earlier operation.
  bool _register(String operationId, String fingerprint) {
    final existing = _operations[operationId];
    if (existing == null) {
      _operations[operationId] = fingerprint;
      return false;
    }
    if (existing != fingerprint) {
      throw const DataFailure(
        DataFailureCode.idempotencyReused,
        'This entry may already have been saved. Check Activity before trying again.',
      );
    }
    return true;
  }

  String _newId() => 'tx-${(++_seq).toString().padLeft(6, '0')}';

  void post(PostCall call, DateTime date) {
    postCalls.add(call);
    _guardWrite();
    final replay = _register(
      call.operationId,
      '${call.accountId}|${call.amount}|${call.type.dbValue}|${call.description}|${call.categoryId}',
    );
    if (replay) return;
    _entries.add(
      _Stored(
        id: _newId(),
        accountId: call.accountId,
        type: call.type,
        amount: call.amount,
        date: date,
        description: call.description,
        categoryId: call.categoryId,
      ),
    );
  }

  void transfer(
    String operationId,
    String from,
    String to,
    int amount,
    DateTime date,
    String? description,
  ) {
    _guardWrite();
    final replay = _register(
      operationId,
      'xfer|$from|$to|$amount|$description',
    );
    if (replay) return;
    final outId = _newId();
    final inId = _newId();
    _entries.add(
      _Stored(
        id: outId,
        accountId: from,
        type: TransactionType.transferOut,
        amount: amount,
        date: date,
        description: description,
        transferId: operationId,
        counterpartAccountId: to,
      ),
    );
    _entries.add(
      _Stored(
        id: inId,
        accountId: to,
        type: TransactionType.transferIn,
        amount: amount,
        date: date,
        description: description,
        transferId: operationId,
        counterpartAccountId: from,
      ),
    );
  }

  void reverse(String operationId, String transactionId, String reason) {
    _guardWrite();
    final original = _entries.firstWhere((e) => e.id == transactionId);
    final replay = _register(operationId, 'rev|$transactionId|$reason');
    if (replay) return;
    if (_entries.any((e) => e.reversalOfId == transactionId)) {
      throw const DataFailure(
        DataFailureCode.conflict,
        'This entry has already been reversed.',
      );
    }
    _entries.add(
      _Stored(
        id: _newId(),
        accountId: original.accountId,
        type: TransactionType.reversal,
        amount: original.amount,
        date: DateTime.now(),
        description: 'Reversal: $reason',
        reversalOfId: transactionId,
      ),
    );
  }

  void reverseTransfer(String operationId, String transferId, String reason) {
    _guardWrite();
    final fingerprint = 'revT|$transferId|$reason';
    if (_operations[operationId] == fingerprint) return; // identical replay
    if (_operations.containsKey(operationId)) {
      throw const DataFailure(
        DataFailureCode.idempotencyReused,
        'This entry may already have been saved. Check Activity before trying again.',
      );
    }
    final legs = _entries
        .where(
          (e) =>
              e.transferId == transferId &&
              (e.type == TransactionType.transferOut ||
                  e.type == TransactionType.transferIn),
        )
        .toList();
    if (legs.isEmpty) {
      throw const DataFailure(
        DataFailureCode.notFound,
        'That transfer could not be found.',
      );
    }
    if (_entries.any((e) => legs.any((l) => l.id == e.reversalOfId))) {
      throw const DataFailure(
        DataFailureCode.conflict,
        'This transfer has already been reversed.',
      );
    }
    _operations[operationId] = fingerprint;
    for (final leg in legs) {
      _entries.add(
        _Stored(
          id: _newId(),
          accountId: leg.accountId,
          type: TransactionType.reversal,
          amount: leg.amount,
          date: DateTime.now(),
          description: 'Reversal: $reason',
          reversalOfId: leg.id,
        ),
      );
    }
  }

  LedgerEntry _toEntry(_Stored e) => LedgerEntry(
    id: e.id,
    accountId: e.accountId,
    type: e.type,
    amount: Money(e.amount),
    signedAmount: Money(_effect(e)),
    date: e.date,
    dateRaw: e.date.toUtc().toIso8601String(),
    isReversed: _entries.any((r) => r.reversalOfId == e.id),
    description: e.description,
    categoryId: e.categoryId,
    reversalOfId: e.reversalOfId,
    transferId: e.transferId,
    counterpartAccountId: e.counterpartAccountId,
  );

  LedgerPage page({
    String? accountId,
    LedgerCursor? after,
    required int limit,
  }) {
    pageRequests.add('${accountId ?? 'all'}|${after?.id ?? 'start'}');
    if (failReads) {
      throw const DataFailure(
        DataFailureCode.network,
        'Cannot reach FinPilot. Check your connection and try again.',
      );
    }

    var rows =
        _entries
            .where((e) => accountId == null || e.accountId == accountId)
            .toList()
          ..sort((a, b) {
            final byDate = b.date.compareTo(a.date);
            return byDate != 0 ? byDate : b.id.compareTo(a.id);
          });
    if (after != null) {
      final cutDate = DateTime.parse(after.dateRaw);
      rows = rows
          .where(
            (e) =>
                e.date.isBefore(cutDate) ||
                (e.date.isAtSameMomentAs(cutDate) &&
                    e.id.compareTo(after.id) < 0),
          )
          .toList();
    }
    final hasMore = rows.length > limit;
    final shown = hasMore ? rows.sublist(0, limit) : rows;
    return LedgerPage(entries: shown.map(_toEntry).toList(), hasMore: hasMore);
  }

  List<Account> accounts() {
    if (failReads) {
      throw const DataFailure(
        DataFailureCode.network,
        'Cannot reach FinPilot. Check your connection and try again.',
      );
    }
    return [
      for (final a in _accounts)
        Account(
          id: a.id,
          name: a.name,
          type: a.type,
          provider: a.provider,
          balance: Money(balanceOf(a.id)),
          openingBalance: Money(a.opening),
          isOverdrawn: balanceOf(a.id) < 0,
        ),
    ];
  }

  List<String> entryDescriptions() =>
      _entries.map((e) => e.description ?? e.type.label).toList();
}

class FakeAccountsRepository implements AccountsRepository {
  FakeAccountsRepository(this.ledger);

  final FakeLedger ledger;
  final List<({String name, AccountType type, int opening, String? provider})>
  createCalls = [];

  @override
  Future<List<Account>> list() async => ledger.accounts();

  @override
  Future<String> create({
    required String name,
    required AccountType type,
    required Money openingBalance,
    String? provider,
  }) async {
    createCalls.add((
      name: name,
      type: type,
      opening: openingBalance.amount,
      provider: provider,
    ));
    if (ledger.nextWriteFailure != null) {
      final f = ledger.nextWriteFailure!;
      ledger.nextWriteFailure = null;
      throw f;
    }
    return ledger.addAccount(
      name.trim(),
      type: type,
      opening: openingBalance.amount,
      provider: provider,
    );
  }

  @override
  Future<void> archive(String accountId) async =>
      ledger.archiveAccount(accountId);
}

class FakeTransactionsRepository implements TransactionsRepository {
  FakeTransactionsRepository(this.ledger);

  final FakeLedger ledger;
  final List<({String operationId, String transactionId, String reason})>
  reverseCalls = [];
  final List<({String operationId, String from, String to, int amount})>
  transferCalls = [];

  @override
  Future<LedgerPage> page({
    String? accountId,
    LedgerCursor? after,
    int limit = 30,
  }) async => ledger.page(accountId: accountId, after: after, limit: limit);

  @override
  Future<void> post({
    required String operationId,
    required String accountId,
    required Money amount,
    required TransactionType type,
    required DateTime date,
    String? description,
    String? categoryId,
  }) async {
    final trimmed = description?.trim();
    ledger.post(
      PostCall(
        operationId,
        accountId,
        amount.amount,
        type,
        (trimmed == null || trimmed.isEmpty) ? null : trimmed,
        categoryId,
      ),
      date,
    );
  }

  @override
  Future<void> transfer({
    required String operationId,
    required String fromAccountId,
    required String toAccountId,
    required Money amount,
    required DateTime date,
    String? description,
  }) async {
    transferCalls.add((
      operationId: operationId,
      from: fromAccountId,
      to: toAccountId,
      amount: amount.amount,
    ));
    ledger.transfer(
      operationId,
      fromAccountId,
      toAccountId,
      amount.amount,
      date,
      description,
    );
  }

  @override
  Future<void> reverse({
    required String operationId,
    required String transactionId,
    required String reason,
  }) async {
    reverseCalls.add((
      operationId: operationId,
      transactionId: transactionId,
      reason: reason,
    ));
    ledger.reverse(operationId, transactionId, reason);
  }

  final List<({String operationId, String transferId, String reason})>
  reverseTransferCalls = [];

  @override
  Future<void> reverseTransfer({
    required String operationId,
    required String transferId,
    required String reason,
  }) async {
    reverseTransferCalls.add((
      operationId: operationId,
      transferId: transferId,
      reason: reason,
    ));
    ledger.reverseTransfer(operationId, transferId, reason);
  }

  @override
  Future<List<Category>> categories() async => ledger.categoryList;
}

/// A ledger plus both repositories wired to it.
class LedgerFixture {
  LedgerFixture() {
    accounts = FakeAccountsRepository(ledger);
    transactions = FakeTransactionsRepository(ledger);
  }

  final ledger = FakeLedger();
  late final FakeAccountsRepository accounts;
  late final FakeTransactionsRepository transactions;
}
