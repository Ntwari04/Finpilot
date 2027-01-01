import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:finpilot/core/errors/data_failure.dart';
import 'package:finpilot/features/accounts/domain/account.dart';
import 'package:finpilot/features/ai/domain/ai_suggestion.dart';
import 'package:finpilot/features/ai/domain/weekly_review.dart';
import 'package:finpilot/features/detections/domain/detected_transaction.dart';
import 'package:finpilot/features/accounts/domain/accounts_repository.dart';
import 'package:finpilot/features/bills/domain/recurring.dart';
import 'package:finpilot/features/debts/domain/debt.dart';
import 'package:finpilot/features/goals/domain/savings_goal.dart';
import 'package:finpilot/features/notifications/domain/app_notification.dart';
import 'package:finpilot/features/budgets/domain/budget.dart';
import 'package:finpilot/features/imports/domain/csv_import.dart';
import 'package:finpilot/features/imports/domain/import_models.dart';
import 'package:finpilot/features/imports/presentation/import_providers.dart';
import 'package:finpilot/features/outbox/domain/connectivity_monitor.dart';
import 'package:finpilot/features/push/domain/push.dart';
import 'package:finpilot/features/outbox/domain/outbox_store.dart';
import 'package:finpilot/features/reconciliation/domain/reconciliation.dart';
import 'package:finpilot/features/reports/domain/report.dart';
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
    this.direction = 1,
  });

  final int direction;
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

  /// Category changes made after an entry was created (latest wins), like the server's history table.
  final Map<String, String?> categoryOverrides = {};

  /// The category an entry currently has; a reversal shows its original's.
  String? effectiveCategory(String id) {
    final e = _entries.firstWhere((x) => x.id == id);
    final target = e.type == TransactionType.reversal ? e.reversalOfId! : id;
    if (categoryOverrides.containsKey(target)) return categoryOverrides[target];
    return _entries.firstWhere((x) => x.id == target).categoryId;
  }

  void setCategory(String transactionId, String? categoryId) {
    _guardWrite();
    _Stored? tx;
    for (final e in _entries) {
      if (e.id == transactionId) tx = e;
    }
    if (tx == null) {
      throw const DataFailure(
        DataFailureCode.notFound,
        'That entry could not be found.',
      );
    }
    if (tx.type == TransactionType.transferIn ||
        tx.type == TransactionType.transferOut ||
        tx.type == TransactionType.reconciliationAdjustment ||
        tx.type == TransactionType.reversal) {
      throw const DataFailure(
        DataFailureCode.validation,
        'Transfers and balance adjustments do not have a category.',
      );
    }
    if (categoryId != null) {
      final cat = categoryList.where((c) => c.id == categoryId).toList();
      if (cat.isEmpty) {
        throw const DataFailure(
          DataFailureCode.validation,
          'That category could not be found.',
        );
      }
      final wantsIncome =
          tx.type == TransactionType.income ||
          tx.type == TransactionType.interest;
      if ((cat.single.kind == CategoryKind.income) != wantsIncome) {
        throw const DataFailure(
          DataFailureCode.validation,
          'That category does not fit this kind of entry.',
        );
      }
    }
    categoryOverrides[transactionId] = categoryId;
  }

  final List<ReconciliationRun> runs = [];

  /// Runs just before a reconciliation confirm is checked; tests use it to move the ledger after a preview.
  void Function()? beforeConfirm;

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
    int? creditLimit,
    int? dueDay,
  }) {
    final id = 'acc-${++_seq}';
    _accounts.add((
      id: id,
      name: name,
      type: type,
      provider: provider,
      opening: opening,
    ));
    if (creditLimit != null || dueDay != null) {
      cards[id] = (limit: creditLimit, day: dueDay);
    }
    return id;
  }

  final Map<String, ({int? limit, int? day})> cards = {};

  void updateAccount(
    String id, {
    required String name,
    required AccountType type,
    String? provider,
    int? creditLimit,
    int? dueDay,
  }) {
    final i = _accounts.indexWhere((a) => a.id == id);
    _accounts[i] = (
      id: id,
      name: name,
      type: type,
      provider: provider,
      opening: _accounts[i].opening,
    );
    cards[id] = (limit: creditLimit, day: dueDay);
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
        return e.amount * e.direction;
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

  /// Every write fails as if the phone had no connection, until turned off again.
  bool failWrites = false;

  void _guardWrite() {
    if (failWrites) {
      throw const DataFailure(
        DataFailureCode.network,
        'Cannot reach FinPilot. Check your connection and try again.',
      );
    }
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

  ReconciliationPreview previewReconciliation(String accountId, int observed) {
    if (failReads) {
      throw const DataFailure(
        DataFailureCode.network,
        'Cannot reach FinPilot. Check your connection and try again.',
      );
    }
    if (!_accounts.any((a) => a.id == accountId)) {
      throw const DataFailure(
        DataFailureCode.notFound,
        'That account could not be found.',
      );
    }
    final calculated = balanceOf(accountId);
    return ReconciliationPreview(
      calculated: Money(calculated),
      observed: Money(observed),
      difference: Money(observed - calculated),
    );
  }

  void confirmReconciliation({
    required String operationId,
    required String accountId,
    required int observed,
    required int expected,
    String? reference,
  }) {
    _guardWrite();
    final fingerprint = 'rec|$accountId|$observed|$reference|$expected';
    if (_operations[operationId] == fingerprint) return; // identical replay
    if (_operations.containsKey(operationId)) {
      throw const DataFailure(
        DataFailureCode.idempotencyReused,
        'This entry may already have been saved. Check Activity before trying again.',
      );
    }
    beforeConfirm?.call();
    final calculated = balanceOf(accountId);
    if (calculated != expected) {
      throw const DataFailure(
        DataFailureCode.balanceChanged,
        'Your account changed while you were checking. Review the new comparison.',
      );
    }
    _operations[operationId] = fingerprint;
    final difference = observed - calculated;
    if (difference != 0) {
      _entries.add(
        _Stored(
          id: _newId(),
          accountId: accountId,
          type: TransactionType.reconciliationAdjustment,
          amount: difference.abs(),
          date: DateTime.now(),
          description: 'Verified balance reconciliation adjustment',
          direction: difference > 0 ? 1 : -1,
        ),
      );
    }
    runs.add(
      ReconciliationRun(
        id: 'run-${(++_seq).toString().padLeft(6, '0')}',
        calculated: Money(calculated),
        observed: Money(observed),
        difference: Money(difference),
        status: difference == 0
            ? ReconciliationStatus.reconciled
            : ReconciliationStatus.adjusted,
        source: 'user_verified',
        sourceReference: (reference == null || reference.trim().isEmpty)
            ? null
            : reference.trim(),
        createdAt: DateTime.now(),
      ),
    );
    _runAccounts[runs.last.id] = accountId;
  }

  final Map<String, String> _runAccounts = {};

  /// Makes only the balance-check history fail (the account list keeps working).
  bool failHistory = false;

  List<ReconciliationRun> historyFor(String accountId) {
    if (failReads || failHistory) {
      throw const DataFailure(
        DataFailureCode.network,
        'Cannot reach FinPilot. Check your connection and try again.',
      );
    }
    return runs
        .where((r) => _runAccounts[r.id] == accountId)
        .toList()
        .reversed
        .toList();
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
    categoryId: effectiveCategory(e.id),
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
          isOverdrawn: balanceOf(a.id) < 0 && a.type != AccountType.creditCard,
          creditLimit: cards[a.id]?.limit == null
              ? null
              : Money(cards[a.id]!.limit!),
          dueDay: cards[a.id]?.day,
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

  bool failList = false;

  @override
  Future<List<Account>> list() async {
    if (failList) {
      throw const DataFailure(DataFailureCode.network, 'Offline.');
    }
    return ledger.accounts();
  }

  @override
  Future<String> create({
    required String name,
    required AccountType type,
    required Money openingBalance,
    String? provider,
    Money? creditLimit,
    int? dueDay,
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
      creditLimit: creditLimit?.amount,
      dueDay: dueDay,
    );
  }

  @override
  Future<void> update({
    required String accountId,
    required String name,
    required AccountType type,
    String? provider,
    Money? creditLimit,
    int? dueDay,
  }) async => ledger.updateAccount(
    accountId,
    name: name,
    type: type,
    provider: provider,
    creditLimit: creditLimit?.amount,
    dueDay: dueDay,
  );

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

  final List<({String transactionId, String? categoryId})> setCategoryCalls =
      [];

  @override
  Future<void> setCategory({
    required String transactionId,
    String? categoryId,
  }) async {
    setCategoryCalls.add((
      transactionId: transactionId,
      categoryId: categoryId,
    ));
    ledger.setCategory(transactionId, categoryId);
  }

  @override
  Future<List<Category>> categories() async => ledger.categoryList;
}

class FakeReconciliationRepository implements ReconciliationRepository {
  FakeReconciliationRepository(this.ledger);

  final FakeLedger ledger;
  final List<({String accountId, int observed})> previewCalls = [];
  final List<
    ({
      String operationId,
      String accountId,
      int observed,
      int expected,
      String? reference,
    })
  >
  confirmCalls = [];

  @override
  Future<ReconciliationPreview> preview({
    required String accountId,
    required Money observed,
  }) async {
    previewCalls.add((accountId: accountId, observed: observed.amount));
    return ledger.previewReconciliation(accountId, observed.amount);
  }

  @override
  Future<void> confirm({
    required String operationId,
    required String accountId,
    required Money observed,
    required Money expectedCalculated,
    String? reference,
  }) async {
    confirmCalls.add((
      operationId: operationId,
      accountId: accountId,
      observed: observed.amount,
      expected: expectedCalculated.amount,
      reference: reference,
    ));
    ledger.confirmReconciliation(
      operationId: operationId,
      accountId: accountId,
      observed: observed.amount,
      expected: expectedCalculated.amount,
      reference: reference,
    );
  }

  @override
  Future<List<ReconciliationRun>> history(String accountId) async =>
      ledger.historyFor(accountId);
}

/// A stand-in for the file dialog: hands back whatever the test queued.
class FakeCsvFilePicker implements CsvFilePicker {
  PickedCsv? next;
  Object? error;
  int calls = 0;

  void queue(String name, String csv) =>
      next = PickedCsv(name: name, bytes: Uint8List.fromList(utf8.encode(csv)));

  @override
  Future<PickedCsv?> pick() async {
    calls++;
    if (error != null) throw error!;
    return next;
  }
}

class ImportCommit {
  ImportCommit(
    this.operationId,
    this.accountId,
    this.fileName,
    this.fileHash,
    this.rows,
    this.allowPartial,
  );

  final String operationId;
  final String accountId;
  final String fileName;
  final String fileHash;
  final List<ImportRow> rows;
  final bool allowPartial;
}

/// Mirrors the server's import rules closely enough to test the screens: row validation, duplicate
/// references (bank id, or a fingerprint with an occurrence count), partial import, idempotent retries.
class FakeImportRepository implements ImportRepository {
  FakeImportRepository(this.ledger);

  final FakeLedger ledger;
  final Set<String> _references = {};
  final Map<String, ({String fingerprint, ImportReport report})> _operations =
      {};
  final List<ImportBatch> batches = [];
  final Map<String, String> _batchAccount = {};
  int _seq = 0;

  /// Rows the server should refuse even though the app thought they were fine.
  final Map<int, String> forceReject = {};

  final List<({String accountId, int rowCount})> dryRunCalls = [];
  final List<ImportCommit> commitCalls = [];
  bool failHistory = false;
  bool failPrevious = false;

  ({List<ImportRow> valid, List<int> duplicates, List<RejectedRow> rejected})
  _classify(String accountId, List<ImportRow> rows) {
    final seen = <String, int>{};
    final valid = <ImportRow>[];
    final duplicates = <int>[];
    final rejected = <RejectedRow>[];
    for (final r in rows) {
      final forced = forceReject[r.row];
      if (forced != null) {
        rejected.add(RejectedRow(row: r.row, reason: forced));
        continue;
      }
      String ref;
      if (r.externalId != null) {
        ref = 'id:$accountId:${r.externalId}';
        if (seen.containsKey(ref)) {
          duplicates.add(r.row);
          continue;
        }
        seen[ref] = 1;
      } else {
        final key =
            '$accountId|${r.isoDate}|${r.type.dbValue}|${r.amount.amount}|${(r.description ?? '').toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim()}';
        final occurrence = (seen[key] ?? 0) + 1;
        seen[key] = occurrence;
        ref = 'fp:$key|$occurrence';
      }
      if (_references.contains(ref)) {
        duplicates.add(r.row);
        continue;
      }
      valid.add(r);
      _pendingRefs[r.row] = ref;
    }
    return (valid: valid, duplicates: duplicates, rejected: rejected);
  }

  final Map<int, String> _pendingRefs = {};

  @override
  Future<ImportReport> dryRun({
    required String accountId,
    required String fileName,
    required String fileHash,
    required List<ImportRow> rows,
  }) async {
    dryRunCalls.add((accountId: accountId, rowCount: rows.length));
    if (ledger.failReads) {
      throw const DataFailure(
        DataFailureCode.network,
        'Cannot reach FinPilot. Check your connection and try again.',
      );
    }
    final c = _classify(accountId, rows);
    return ImportReport(
      dryRun: true,
      imported: c.valid.length,
      duplicates: c.duplicates,
      rejected: c.rejected,
    );
  }

  @override
  Future<ImportReport> commit({
    required String operationId,
    required String accountId,
    required String fileName,
    required String fileHash,
    required List<ImportRow> rows,
    required bool allowPartial,
  }) async {
    commitCalls.add(
      ImportCommit(
        operationId,
        accountId,
        fileName,
        fileHash,
        rows,
        allowPartial,
      ),
    );
    if (ledger.nextWriteFailure != null) {
      final f = ledger.nextWriteFailure!;
      ledger.nextWriteFailure = null;
      throw f;
    }
    final fingerprint =
        '$accountId|$fileName|$fileHash|$allowPartial|${rows.map((r) => r.toJson()).join(';')}';
    final existing = _operations[operationId];
    if (existing != null) {
      if (existing.fingerprint != fingerprint) {
        throw const DataFailure(
          DataFailureCode.idempotencyReused,
          'This entry may already have been saved. Check Activity before trying again.',
        );
      }
      return existing.report;
    }
    final c = _classify(accountId, rows);
    if (c.rejected.isNotEmpty && !allowPartial) {
      throw const DataFailure(
        DataFailureCode.validation,
        'Some rows cannot be imported. Review them and confirm to import the rest.',
      );
    }
    final batchId = 'batch-${(++_seq).toString().padLeft(4, '0')}';
    for (final r in c.valid) {
      _references.add(_pendingRefs[r.row]!);
      ledger.seedEntry(
        accountId,
        r.type == ImportRowType.income
            ? TransactionType.income
            : TransactionType.expense,
        r.amount.amount,
        DateTime(r.date.year, r.date.month, r.date.day, 12),
        description: r.description,
      );
    }
    batches.insert(
      0,
      ImportBatch(
        id: batchId,
        fileName: fileName,
        totalRows: rows.length,
        importedCount: c.valid.length,
        duplicateCount: c.duplicates.length,
        rejectedCount: c.rejected.length,
        createdAt: DateTime.now(),
      ),
    );
    _batchAccount[batchId] = accountId;
    _fileHashes[batchId] = fileHash;
    final report = ImportReport(
      dryRun: false,
      imported: c.valid.length,
      duplicates: c.duplicates,
      rejected: c.rejected,
      batchId: batchId,
    );
    _operations[operationId] = (fingerprint: fingerprint, report: report);
    return report;
  }

  final Map<String, String> _fileHashes = {};

  @override
  Future<List<ImportBatch>> history(String accountId) async {
    if (failHistory || ledger.failReads) {
      throw const DataFailure(
        DataFailureCode.network,
        'Cannot reach FinPilot. Check your connection and try again.',
      );
    }
    return batches.where((b) => _batchAccount[b.id] == accountId).toList();
  }

  @override
  Future<ImportBatch?> previousImport({
    required String accountId,
    required String fileHash,
  }) async {
    if (failPrevious) {
      throw const DataFailure(
        DataFailureCode.network,
        'Cannot reach FinPilot. Check your connection and try again.',
      );
    }
    for (final b in batches) {
      if (_batchAccount[b.id] == accountId && _fileHashes[b.id] == fileHash) {
        return b;
      }
    }
    return null;
  }
}

/// Mirrors the server's budget rules closely enough to test the screens: only received income can be
/// allocated (or the planned income in planning mode), raising an allocation past that is refused, lowering
/// is always allowed. Received income and spending are set directly by the test.
class FakeBudgetRepository implements BudgetRepository {
  FakeBudgetRepository(this.ledger);

  final FakeLedger ledger;

  final Map<String, int> received = {};
  final Map<String, Map<String, int>> spent = {};
  final Map<String, int> uncategorised = {};
  final Map<String, Map<String, int>> allocations = {};
  final Map<String, BudgetMode> modes = {};
  final Map<String, int?> planned = {};
  final Set<String> created = {};

  bool failStatus = false;
  final List<({DateTime month, String categoryId, int amount})>
  allocationCalls = [];
  final List<({DateTime month, BudgetMode mode, int? planned})> modeCalls = [];
  final List<DateTime> statusCalls = [];

  static String key(DateTime month) =>
      '${month.year}-${month.month.toString().padLeft(2, '0')}';

  void receive(DateTime month, int amount) => received[key(month)] = amount;
  void spend(DateTime month, String categoryId, int amount) =>
      (spent[key(month)] ??= {})[categoryId] = amount;

  String _name(String id) =>
      ledger.categoryList.firstWhere((c) => c.id == id).name;

  int _available(String k) =>
      (modes[k] ?? BudgetMode.received) == BudgetMode.planning
      ? (planned[k] ?? 0)
      : ((received[k] ?? 0) < 0 ? 0 : (received[k] ?? 0));

  @override
  Future<BudgetStatus> status(DateTime month) async {
    statusCalls.add(month);
    if (failStatus || ledger.failReads) {
      throw const DataFailure(
        DataFailureCode.network,
        'Cannot reach FinPilot. Check your connection and try again.',
      );
    }
    final k = key(month);
    final alloc = allocations[k] ?? {};
    final spentHere = spent[k] ?? {};
    final available = _available(k);
    final allocated = alloc.values.fold<int>(0, (a, b) => a + b);
    final categories = [
      for (final e in alloc.entries)
        BudgetCategory(
          categoryId: e.key,
          name: _name(e.key),
          allocated: Money(e.value),
          spent: Money(spentHere[e.key] ?? 0),
        ),
    ]..sort((a, b) => a.name.compareTo(b.name));
    final unbudgeted = [
      for (final e in spentHere.entries)
        if (!alloc.containsKey(e.key) && e.value != 0)
          UnbudgetedSpend(
            categoryId: e.key,
            name: _name(e.key),
            spent: Money(e.value),
          ),
    ]..sort((a, b) => a.name.compareTo(b.name));
    return BudgetStatus(
      month: DateTime(month.year, month.month),
      exists: created.contains(k),
      mode: modes[k] ?? BudgetMode.received,
      plannedIncome: planned[k] == null ? null : Money(planned[k]!),
      receivedIncome: Money(received[k] ?? 0),
      available: Money(available),
      allocated: Money(allocated),
      unallocated: Money(available - allocated),
      totalSpent: Money(
        spentHere.values.fold<int>(0, (a, b) => a + b) +
            (uncategorised[k] ?? 0),
      ),
      uncategorisedSpent: Money(uncategorised[k] ?? 0),
      categories: categories,
      unbudgeted: unbudgeted,
    );
  }

  void _guard() {
    if (ledger.failWrites) {
      throw const DataFailure(
        DataFailureCode.network,
        'Cannot reach FinPilot. Check your connection and try again.',
      );
    }
    if (ledger.nextWriteFailure != null) {
      final f = ledger.nextWriteFailure!;
      ledger.nextWriteFailure = null;
      throw f;
    }
  }

  @override
  Future<void> setAllocation({
    required DateTime month,
    required String categoryId,
    required Money amount,
  }) async {
    allocationCalls.add((
      month: month,
      categoryId: categoryId,
      amount: amount.amount,
    ));
    _guard();
    final k = key(month);
    final cat = ledger.categoryList.where((c) => c.id == categoryId).toList();
    if (cat.isEmpty) {
      throw const DataFailure(
        DataFailureCode.validation,
        'That category could not be found.',
      );
    }
    if (cat.single.kind != CategoryKind.expense) {
      throw const DataFailure(
        DataFailureCode.validation,
        'That category does not fit this kind of entry.',
      );
    }
    if (amount.amount < 0) {
      throw const DataFailure(
        DataFailureCode.validation,
        'Enter an amount greater than zero.',
      );
    }
    created.add(k);
    final alloc = allocations[k] ??= {};
    final existing = alloc[categoryId] ?? 0;
    if (amount.amount > existing) {
      final others = alloc.entries
          .where((e) => e.key != categoryId)
          .fold<int>(0, (a, e) => a + e.value);
      if (others + amount.amount > _available(k)) {
        throw const DataFailure(
          DataFailureCode.validation,
          'That is more than is available to allocate this month.',
        );
      }
    }
    if (amount.amount == 0) {
      alloc.remove(categoryId);
    } else {
      alloc[categoryId] = amount.amount;
    }
  }

  @override
  Future<void> setMode({
    required DateTime month,
    required BudgetMode mode,
    Money? plannedIncome,
  }) async {
    modeCalls.add((month: month, mode: mode, planned: plannedIncome?.amount));
    _guard();
    final k = key(month);
    if (mode == BudgetMode.planning &&
        (plannedIncome == null || plannedIncome.amount < 0)) {
      throw const DataFailure(
        DataFailureCode.validation,
        'Enter the income you expect, as a whole number of RWF.',
      );
    }
    created.add(k);
    modes[k] = mode;
    planned[k] = mode == BudgetMode.planning ? plannedIncome!.amount : null;
  }
}

class _FakeItem {
  _FakeItem({
    required this.id,
    required this.kind,
    required this.name,
    required this.amount,
    required this.frequency,
    required this.start,
    this.status = RecurringStatus.active,
    this.accountId,
    this.categoryId,
  });

  final String id;
  final RecurringKind kind;
  String name;
  int amount;
  RecurringFrequency frequency;
  DateTime start;
  RecurringStatus status;
  String? accountId;
  String? categoryId;
}

class _FakeOccurrence {
  _FakeOccurrence(this.id, this.itemId, this.due, this.expected);

  final String id;
  final String itemId;
  final DateTime due;
  int expected;
  bool skipped = false;
  final List<int> payments = [];
}

/// Mirrors the server's bill rules closely enough to test the screens: a schedule only expects, payments
/// become ledger entries, a replay with the same operation id counts once, an occurrence with a payment cannot
/// be skipped, a cancelled schedule is final. Tests set up schedules and due dates directly.
class FakeRecurringRepository implements RecurringRepository {
  FakeRecurringRepository(this.ledger)
    : today = DateTime(
        DateTime.now().year,
        DateTime.now().month,
        DateTime.now().day,
      );

  final FakeLedger ledger;
  final DateTime today;

  final List<_FakeItem> _items = [];
  final List<_FakeOccurrence> _occurrences = [];
  final Set<String> _paymentOps = {};
  int _seq = 0;

  bool failOverview = false;
  final List<String> createCalls = [];
  final List<String> updateCalls = [];
  final List<({String id, RecurringStatus status})> statusCalls = [];
  final List<({String id, bool skipped})> skipCalls = [];
  final List<
    ({String occurrenceId, String accountId, int amount, String operationId})
  >
  paymentCalls = [];

  /// Adds a schedule with one due date at [due] (and none other).
  String seed({
    required String name,
    required int amount,
    required DateTime due,
    RecurringKind kind = RecurringKind.bill,
    RecurringFrequency frequency = RecurringFrequency.monthly,
    RecurringStatus status = RecurringStatus.active,
    String? accountId,
    String? categoryId,
    int paid = 0,
    bool skipped = false,
  }) {
    final id = 'rec-${++_seq}';
    _items.add(
      _FakeItem(
        id: id,
        kind: kind,
        name: name,
        amount: amount,
        frequency: frequency,
        start: due,
        status: status,
        accountId: accountId,
        categoryId: categoryId,
      ),
    );
    final occ = _FakeOccurrence('occ-${++_seq}', id, due, amount)
      ..skipped = skipped;
    if (paid > 0) occ.payments.add(paid);
    _occurrences.add(occ);
    return id;
  }

  /// The id of the first due date of the schedule called [name].
  String occurrenceOf(String name) => _occurrences
      .firstWhere(
        (o) => _items.firstWhere((i) => i.id == o.itemId).name == name,
      )
      .id;

  int paidOn(String name) => _occurrences
      .where((o) => _items.firstWhere((i) => i.id == o.itemId).name == name)
      .expand((o) => o.payments)
      .fold(0, (a, b) => a + b);

  RecurringStatus statusOf(String name) =>
      _items.firstWhere((i) => i.name == name).status;

  int amountOf(String name) => _items.firstWhere((i) => i.name == name).amount;

  bool get hasItems => _items.isNotEmpty;

  OccurrenceStatus _statusOf(_FakeOccurrence o) {
    final paid = o.payments.fold(0, (a, b) => a + b);
    if (o.skipped) return OccurrenceStatus.skipped;
    if (paid >= o.expected) return OccurrenceStatus.paid;
    if (o.due.isBefore(today)) return OccurrenceStatus.overdue;
    if (paid > 0) return OccurrenceStatus.partial;
    return OccurrenceStatus.upcoming;
  }

  void _guard() {
    if (ledger.failWrites) {
      throw const DataFailure(
        DataFailureCode.network,
        'Cannot reach FinPilot. Check your connection and try again.',
      );
    }
    if (ledger.nextWriteFailure != null) {
      final f = ledger.nextWriteFailure!;
      ledger.nextWriteFailure = null;
      throw f;
    }
  }

  @override
  Future<RecurringOverview> overview() async {
    if (failOverview || ledger.failReads) {
      throw const DataFailure(
        DataFailureCode.network,
        'Cannot reach FinPilot. Check your connection and try again.',
      );
    }
    final occurrences = [..._occurrences]
      ..sort((a, b) => a.due.compareTo(b.due));
    return RecurringOverview(
      today: today,
      items: [
        for (final i in _items)
          RecurringItem(
            id: i.id,
            kind: i.kind,
            name: i.name,
            amount: Money(i.amount),
            frequency: i.frequency,
            startDate: i.start,
            status: i.status,
            accountId: i.accountId,
            categoryId: i.categoryId,
            nextDue: i.status == RecurringStatus.active
                ? _occurrences
                      .where(
                        (o) =>
                            o.itemId == i.id &&
                            !o.skipped &&
                            !o.due.isBefore(today),
                      )
                      .map((o) => o.due)
                      .fold<DateTime?>(
                        null,
                        (a, b) => a == null || b.isBefore(a) ? b : a,
                      )
                : null,
          ),
      ],
      occurrences: [
        for (final o in occurrences)
          RecurringOccurrence(
            id: o.id,
            itemId: o.itemId,
            name: _items.firstWhere((i) => i.id == o.itemId).name,
            kind: _items.firstWhere((i) => i.id == o.itemId).kind,
            dueDate: o.due,
            expected: Money(o.expected),
            paid: Money(o.payments.fold(0, (a, b) => a + b)),
            status: _statusOf(o),
          ),
      ],
    );
  }

  @override
  Future<MonthSchedule> monthSchedule(DateTime month) async {
    var income = 0;
    var bills = 0;
    for (final o in _occurrences) {
      final item = _items.firstWhere((i) => i.id == o.itemId);
      if (o.skipped || o.due.year != month.year || o.due.month != month.month) {
        continue;
      }
      if (item.kind == RecurringKind.income) {
        income += o.expected;
      } else {
        bills += o.expected;
      }
    }
    return MonthSchedule(
      month: DateTime(month.year, month.month),
      scheduledIncome: Money(income),
      scheduledBills: Money(bills),
    );
  }

  void _validate(String name, Money amount) {
    if (name.trim().isEmpty || name.trim().length > 80) {
      throw const DataFailure(
        DataFailureCode.validation,
        'Enter a name of 1 to 80 characters.',
      );
    }
    if (amount.amount <= 0) {
      throw const DataFailure(
        DataFailureCode.validation,
        'Enter an amount greater than zero.',
      );
    }
  }

  @override
  Future<String> create({
    required RecurringKind kind,
    required String name,
    required Money amount,
    required RecurringFrequency frequency,
    required DateTime startDate,
    String? accountId,
    String? categoryId,
  }) async {
    createCalls.add(name);
    _guard();
    _validate(name, amount);
    final id = 'rec-${++_seq}';
    _items.add(
      _FakeItem(
        id: id,
        kind: kind,
        name: name.trim(),
        amount: amount.amount,
        frequency: frequency,
        start: startDate,
        accountId: accountId,
        categoryId: categoryId,
      ),
    );
    if (!startDate.isBefore(today)) {
      _occurrences.add(
        _FakeOccurrence('occ-${++_seq}', id, startDate, amount.amount),
      );
    }
    return id;
  }

  @override
  Future<void> update({
    required String id,
    required String name,
    required Money amount,
    required RecurringFrequency frequency,
    required DateTime startDate,
    String? accountId,
    String? categoryId,
  }) async {
    updateCalls.add(name);
    _guard();
    final item = _items.firstWhere((i) => i.id == id);
    if (item.status == RecurringStatus.cancelled) {
      throw const DataFailure(
        DataFailureCode.conflict,
        'This schedule was cancelled and cannot be changed. Add a new one instead.',
      );
    }
    _validate(name, amount);
    if (amount.amount != item.amount) {
      for (final o in _occurrences) {
        if (o.itemId == id &&
            !o.due.isBefore(today) &&
            !o.skipped &&
            o.payments.isEmpty) {
          o.expected = amount.amount;
        }
      }
    }
    item
      ..name = name.trim()
      ..amount = amount.amount
      ..frequency = frequency
      ..start = startDate
      ..accountId = accountId
      ..categoryId = categoryId;
  }

  @override
  Future<void> setStatus(String id, RecurringStatus status) async {
    statusCalls.add((id: id, status: status));
    _guard();
    final item = _items.firstWhere((i) => i.id == id);
    if (item.status == status) return;
    if (item.status == RecurringStatus.cancelled) {
      throw const DataFailure(
        DataFailureCode.conflict,
        'This schedule was cancelled and cannot be changed. Add a new one instead.',
      );
    }
    if (status != RecurringStatus.active) {
      _occurrences.removeWhere(
        (o) =>
            o.itemId == id &&
            !o.due.isBefore(today) &&
            !o.skipped &&
            o.payments.isEmpty,
      );
    }
    item.status = status;
  }

  @override
  Future<void> setSkipped(String occurrenceId, {required bool skipped}) async {
    skipCalls.add((id: occurrenceId, skipped: skipped));
    _guard();
    final o = _occurrences.firstWhere((o) => o.id == occurrenceId);
    if (skipped && o.payments.isNotEmpty) {
      throw const DataFailure(
        DataFailureCode.conflict,
        'A payment has been recorded for this one, so it cannot be skipped.',
      );
    }
    o.skipped = skipped;
  }

  @override
  Future<void> recordPayment({
    required String operationId,
    required String occurrenceId,
    required String accountId,
    required Money amount,
    required DateTime date,
    String? description,
  }) async {
    paymentCalls.add((
      occurrenceId: occurrenceId,
      accountId: accountId,
      amount: amount.amount,
      operationId: operationId,
    ));
    _guard();
    final o = _occurrences.firstWhere((o) => o.id == occurrenceId);
    if (o.skipped) {
      throw const DataFailure(
        DataFailureCode.conflict,
        'That due date was skipped. Bring it back to record a payment.',
      );
    }
    final item = _items.firstWhere((i) => i.id == o.itemId);
    final text = description?.trim();
    ledger.post(
      PostCall(
        operationId,
        accountId,
        amount.amount,
        item.kind == RecurringKind.bill
            ? TransactionType.expense
            : TransactionType.income,
        (text == null || text.isEmpty) ? item.name : text,
        item.categoryId,
      ),
      date,
    );
    if (_paymentOps.add(operationId)) o.payments.add(amount.amount);
  }
}

/// A connection the test can switch on and off.
class FakeConnectivity implements ConnectivityMonitor {
  bool online = true;
  final _changes = StreamController<bool>.broadcast();

  @override
  Future<bool> isOnline() async => online;

  @override
  Stream<bool> get onlineChanges => _changes.stream;

  void set(bool value) {
    online = value;
    _changes.add(value);
  }
}

/// Mirrors the server's goal rules closely enough to test the screens: progress is computed from the history,
/// a withdrawal cannot exceed what is saved, a replay with the same operation id counts once, an archived goal
/// takes no changes. Tests seed goals and the transfers a contribution could be based on.
class FakeGoalsRepository implements GoalsRepository {
  FakeGoalsRepository(this.ledger)
    : today = DateTime(
        DateTime.now().year,
        DateTime.now().month,
        DateTime.now().day,
      );

  final FakeLedger ledger;
  final DateTime today;

  final List<_FakeGoal> _goals = [];
  final Map<String, List<GoalContribution>> _history = {};
  final Set<String> _ops = {};
  final List<LinkableTransfer> linkable = [];
  int _seq = 0;

  bool failOverview = false;
  bool failNextContribution = false;
  final List<String> createCalls = [];
  final List<String> updateCalls = [];
  final List<({String id, bool archived})> archiveCalls = [];
  final List<
    ({
      String operationId,
      String goalId,
      ContributionKind kind,
      int amount,
      String? transactionId,
    })
  >
  contributionCalls = [];

  String seed({
    required String name,
    required int target,
    DateTime? targetDate,
    int saved = 0,
    bool archived = false,
    String? accountId,
  }) {
    final id = 'goal-${++_seq}';
    _goals.add(
      _FakeGoal(id, name, target, targetDate, accountId)..archived = archived,
    );
    _history[id] = [];
    if (saved > 0) {
      _history[id]!.add(
        GoalContribution(
          id: 'c-${++_seq}',
          kind: ContributionKind.contribution,
          amount: Money(saved),
          date: today,
          counts: true,
        ),
      );
    }
    return id;
  }

  int _saved(String id) {
    var total = 0;
    for (final c in _history[id]!) {
      if (!c.counts) continue;
      total += c.kind == ContributionKind.contribution
          ? c.amount.amount
          : -c.amount.amount;
    }
    return total < 0 ? 0 : total;
  }

  SavingsGoal _view(_FakeGoal g) {
    final saved = _saved(g.id);
    final remaining = g.target - saved < 0 ? 0 : g.target - saved;
    final complete = saved >= g.target;
    final date = g.targetDate;
    final days = date?.difference(today).inDays;
    final overdue = !complete && days != null && days < 0;
    int? monthly;
    if (!complete && days != null && days >= 0) {
      monthly = days == 0 ? remaining : (remaining * 30.4375 / days).ceil();
    }
    return SavingsGoal(
      id: g.id,
      name: g.name,
      target: Money(g.target),
      saved: Money(saved),
      remaining: Money(remaining),
      isComplete: complete,
      isOverdue: overdue,
      isArchived: g.archived,
      targetDate: date,
      accountId: g.accountId,
      daysLeft: days,
      monthlyNeeded: monthly == null ? null : Money(monthly),
    );
  }

  _FakeGoal _find(String id) {
    final g = _goals.where((g) => g.id == id).firstOrNull;
    if (g == null) {
      throw const DataFailure(
        DataFailureCode.notFound,
        'That goal could not be found.',
      );
    }
    return g;
  }

  static const _archivedFailure = DataFailure(
    DataFailureCode.conflict,
    'This goal is archived. Bring it back to change it.',
  );

  @override
  Future<GoalsOverview> overview() async {
    if (failOverview) {
      throw const DataFailure(DataFailureCode.network, 'No connection.');
    }
    final views = [for (final g in _goals) _view(g)];
    views.sort(
      (a, b) => a.isArchived == b.isArchived ? 0 : (a.isArchived ? 1 : -1),
    );
    return GoalsOverview(today: today, goals: views);
  }

  @override
  Future<List<GoalContribution>> contributions(String goalId) async =>
      _history[goalId]!.reversed.toList();

  @override
  Future<List<LinkableTransfer>> linkableTransfers(String goalId) async =>
      List.of(linkable);

  @override
  Future<String> create({
    required String name,
    required Money target,
    DateTime? targetDate,
    String? accountId,
  }) async {
    createCalls.add(name);
    return seed(
      name: name,
      target: target.amount,
      targetDate: targetDate,
      accountId: accountId,
    );
  }

  @override
  Future<void> update({
    required String id,
    required String name,
    required Money target,
    DateTime? targetDate,
    String? accountId,
  }) async {
    updateCalls.add(name);
    final g = _find(id);
    if (g.archived) throw _archivedFailure;
    g.name = name;
    g.target = target.amount;
    g.targetDate = targetDate;
    g.accountId = accountId;
  }

  @override
  Future<void> setArchived(String id, {required bool archived}) async {
    archiveCalls.add((id: id, archived: archived));
    _find(id).archived = archived;
  }

  @override
  Future<void> addContribution({
    required String operationId,
    required String goalId,
    required ContributionKind kind,
    required Money amount,
    required DateTime date,
    String? note,
    String? transactionId,
  }) async {
    contributionCalls.add((
      operationId: operationId,
      goalId: goalId,
      kind: kind,
      amount: amount.amount,
      transactionId: transactionId,
    ));
    if (failNextContribution) {
      failNextContribution = false;
      throw const DataFailure(DataFailureCode.network, 'No connection.');
    }
    if (_ops.contains(operationId)) return;
    final g = _find(goalId);
    if (g.archived) throw _archivedFailure;
    if (kind == ContributionKind.withdrawal && amount.amount > _saved(goalId)) {
      throw const DataFailure(
        DataFailureCode.validation,
        'You cannot take out more than has been set aside for this goal.',
      );
    }
    _ops.add(operationId);
    _history[goalId]!.add(
      GoalContribution(
        id: 'c-${++_seq}',
        kind: kind,
        amount: amount,
        date: date,
        note: (note == null || note.trim().isEmpty) ? null : note.trim(),
        transactionId: transactionId,
        counts: true,
      ),
    );
  }
}

class _FakeGoal {
  _FakeGoal(this.id, this.name, this.target, this.targetDate, this.accountId);

  final String id;
  String name;
  int target;
  DateTime? targetDate;
  String? accountId;
  bool archived = false;
}

/// Mirrors the server's debt rules closely enough to test the screens: the balance is the starting balance less
/// the principal paid, interest and fees never change it, a payment is one ledger expense for the whole amount, a
/// replay with the same operation id counts once, principal cannot exceed the balance, an archived debt takes no
/// payments. Tests seed debts directly.
class FakeDebtsRepository implements DebtsRepository {
  FakeDebtsRepository(this.ledger)
    : today = DateTime(
        DateTime.now().year,
        DateTime.now().month,
        DateTime.now().day,
      );

  final FakeLedger ledger;
  final DateTime today;

  final List<_FakeDebt> _debts = [];
  final Map<String, List<DebtPayment>> _history = {};
  final Set<String> _ops = {};
  int _seq = 0;

  bool failOverview = false;
  bool failNextPayment = false;
  final List<String> createCalls = [];
  final List<String> updateCalls = [];
  final List<({String id, bool archived})> archiveCalls = [];
  final List<
    ({
      String operationId,
      String debtId,
      String accountId,
      int principal,
      int interest,
      int fee,
    })
  >
  paymentCalls = [];

  String seed({
    required String name,
    required int balance,
    String? creditor,
    int? minimum,
    int? dueDay,
    int paid = 0,
    bool archived = false,
  }) {
    final id = 'debt-${++_seq}';
    _debts.add(
      _FakeDebt(id, name, creditor, balance, minimum, dueDay)
        ..archived = archived,
    );
    _history[id] = [];
    if (paid > 0) {
      _history[id]!.add(
        DebtPayment(
          id: 'p-${++_seq}',
          principal: Money(paid),
          interest: const Money(0),
          fee: const Money(0),
          total: Money(paid),
          date: today,
          counts: true,
        ),
      );
    }
    return id;
  }

  int _principalPaid(String id) => _history[id]!
      .where((p) => p.counts)
      .fold(0, (a, p) => a + p.principal.amount);

  DateTime? _nextDue(int? day) {
    if (day == null) return null;
    DateTime clamp(int year, int month) {
      final last = DateTime(year, month + 1, 0).day;
      return DateTime(year, month, day < last ? day : last);
    }

    final thisMonth = clamp(today.year, today.month);
    return thisMonth.isBefore(today)
        ? clamp(today.year, today.month + 1)
        : thisMonth;
  }

  Debt _view(_FakeDebt d) {
    final paid = _principalPaid(d.id);
    final balance = d.starting - paid;
    final next = _nextDue(d.dueDay);
    final counted = _history[d.id]!.where((p) => p.counts);
    return Debt(
      id: d.id,
      name: d.name,
      creditor: d.creditor,
      startingBalance: Money(d.starting),
      balance: Money(balance),
      isPaidOff: balance <= 0,
      isArchived: d.archived,
      minimumPayment: d.minimum == null ? null : Money(d.minimum!),
      dueDay: d.dueDay,
      nextDueDate: next,
      daysUntilDue: next?.difference(today).inDays,
      principalPaid: Money(paid),
      interestPaid: Money(counted.fold(0, (a, p) => a + p.interest.amount)),
      feesPaid: Money(counted.fold(0, (a, p) => a + p.fee.amount)),
      lastPaymentOn: counted.isEmpty ? null : counted.last.date,
    );
  }

  _FakeDebt _find(String id) {
    final d = _debts.where((d) => d.id == id).firstOrNull;
    if (d == null) {
      throw const DataFailure(
        DataFailureCode.notFound,
        'That debt could not be found.',
      );
    }
    return d;
  }

  static const _archivedFailure = DataFailure(
    DataFailureCode.conflict,
    'This debt is archived. Bring it back to change it.',
  );

  @override
  Future<DebtsOverview> overview() async {
    if (failOverview) {
      throw const DataFailure(DataFailureCode.network, 'No connection.');
    }
    final views = [for (final d in _debts) _view(d)];
    views.sort(
      (a, b) => a.isArchived == b.isArchived ? 0 : (a.isArchived ? 1 : -1),
    );
    return DebtsOverview(today: today, debts: views);
  }

  @override
  Future<List<DebtPayment>> payments(String debtId) async =>
      _history[debtId]!.reversed.toList();

  @override
  Future<String> create({
    required String name,
    String? creditor,
    required Money startingBalance,
    Money? minimumPayment,
    int? dueDay,
  }) async {
    createCalls.add(name);
    final c = creditor?.trim() ?? '';
    return seed(
      name: name,
      balance: startingBalance.amount,
      creditor: c.isEmpty ? null : c,
      minimum: minimumPayment?.amount,
      dueDay: dueDay,
    );
  }

  @override
  Future<void> update({
    required String id,
    required String name,
    String? creditor,
    required Money startingBalance,
    Money? minimumPayment,
    int? dueDay,
  }) async {
    updateCalls.add(name);
    final d = _find(id);
    if (d.archived) throw _archivedFailure;
    if (startingBalance.amount < _principalPaid(id)) {
      throw const DataFailure(
        DataFailureCode.validation,
        'The starting balance cannot be less than what has already been paid off.',
      );
    }
    final c = creditor?.trim() ?? '';
    d.name = name;
    d.creditor = c.isEmpty ? null : c;
    d.starting = startingBalance.amount;
    d.minimum = minimumPayment?.amount;
    d.dueDay = dueDay;
  }

  @override
  Future<void> setArchived(String id, {required bool archived}) async {
    archiveCalls.add((id: id, archived: archived));
    _find(id).archived = archived;
  }

  @override
  Future<void> recordPayment({
    required String operationId,
    required String debtId,
    required String accountId,
    required Money principal,
    required Money interest,
    required Money fee,
    required DateTime date,
    String? note,
  }) async {
    paymentCalls.add((
      operationId: operationId,
      debtId: debtId,
      accountId: accountId,
      principal: principal.amount,
      interest: interest.amount,
      fee: fee.amount,
    ));
    if (failNextPayment) {
      failNextPayment = false;
      throw const DataFailure(DataFailureCode.network, 'No connection.');
    }
    if (_ops.contains(operationId)) return;
    final d = _find(debtId);
    if (d.archived) throw _archivedFailure;
    if (principal.amount > d.starting - _principalPaid(debtId)) {
      throw const DataFailure(
        DataFailureCode.validation,
        'The part that reduces the debt is more than is still owed.',
      );
    }
    final total = principal.amount + interest.amount + fee.amount;
    final text = note?.trim() ?? '';
    ledger.post(
      PostCall(
        operationId,
        accountId,
        total,
        TransactionType.expense,
        text.isEmpty ? 'Payment: ${d.name}' : text,
        null,
      ),
      date,
    );
    _ops.add(operationId);
    _history[debtId]!.add(
      DebtPayment(
        id: 'p-${++_seq}',
        principal: principal,
        interest: interest,
        fee: fee,
        total: Money(total),
        date: date,
        note: text.isEmpty ? null : text,
        counts: true,
      ),
    );
  }
}

class _FakeDebt {
  _FakeDebt(
    this.id,
    this.name,
    this.creditor,
    this.starting,
    this.minimum,
    this.dueDay,
  );

  final String id;
  String name;
  String? creditor;
  int starting;
  int? minimum;
  int? dueDay;
  bool archived = false;
}

/// Keeps reminders in memory. Tests add reminders that already exist, or ones that only appear when the app asks
/// for any that have become due (as the database does), and a repeat request never adds them twice.
class FakeNotificationsRepository implements NotificationsRepository {
  final List<AppNotification> _items = [];
  final List<AppNotification> _becomingDue = [];
  NotificationPreferences _prefs = const NotificationPreferences();
  int _seq = 0;

  bool failInbox = false;
  bool failGenerate = false;
  int generateCalls = 0;
  final List<String> markReadCalls = [];
  int markAllCalls = 0;
  final List<NotificationPreferences> savedPreferences = [];

  AppNotification _make({
    required String title,
    required String body,
    required NotificationKind kind,
    required String entityType,
    required String entityId,
    bool read = false,
  }) => AppNotification(
    id: 'n-${++_seq}',
    kind: kind,
    title: title,
    body: body,
    entityType: entityType,
    entityId: entityId,
    createdAt: DateTime.now(),
    isRead: read,
  );

  /// A reminder that already exists.
  void add({
    required String title,
    String body = 'Details.',
    NotificationKind kind = NotificationKind.billDue,
    String entityType = 'recurring_occurrence',
    String entityId = 'occ-1',
    bool read = false,
  }) => _items.insert(
    0,
    _make(
      title: title,
      body: body,
      kind: kind,
      entityType: entityType,
      entityId: entityId,
      read: read,
    ),
  );

  /// A reminder the database will create the next time the app asks for due ones.
  void addWhenDue({
    required String title,
    String body = 'Details.',
    NotificationKind kind = NotificationKind.billDue,
    String entityType = 'recurring_occurrence',
    String entityId = 'occ-1',
  }) => _becomingDue.add(
    _make(
      title: title,
      body: body,
      kind: kind,
      entityType: entityType,
      entityId: entityId,
    ),
  );

  @override
  Future<int> generate() async {
    generateCalls++;
    if (failGenerate) {
      throw const DataFailure(DataFailureCode.network, 'No connection.');
    }
    final n = _becomingDue.length;
    _items.insertAll(0, _becomingDue.reversed);
    _becomingDue.clear();
    return n;
  }

  @override
  Future<NotificationInbox> inbox() async {
    if (failInbox) {
      throw const DataFailure(DataFailureCode.network, 'No connection.');
    }
    return NotificationInbox(
      unread: _items.where((n) => !n.isRead).length,
      items: List.of(_items),
    );
  }

  void _replace(String id, AppNotification Function(AppNotification) f) {
    final i = _items.indexWhere((n) => n.id == id);
    if (i < 0) {
      throw const DataFailure(
        DataFailureCode.notFound,
        'That reminder could not be found.',
      );
    }
    _items[i] = f(_items[i]);
  }

  AppNotification _asRead(AppNotification n) => AppNotification(
    id: n.id,
    kind: n.kind,
    title: n.title,
    body: n.body,
    entityType: n.entityType,
    entityId: n.entityId,
    dueOn: n.dueOn,
    createdAt: n.createdAt,
    isRead: true,
  );

  @override
  Future<void> markRead(String id) async {
    markReadCalls.add(id);
    _replace(id, _asRead);
  }

  @override
  Future<void> markAllRead() async {
    markAllCalls++;
    for (var i = 0; i < _items.length; i++) {
      _items[i] = _asRead(_items[i]);
    }
  }

  @override
  Future<NotificationPreferences> preferences() async => _prefs;

  @override
  Future<void> savePreferences(NotificationPreferences preferences) async {
    savedPreferences.add(preferences);
    _prefs = preferences;
  }
}

/// Builds reports from entries the test adds, with the same shape as the server's: lines grouped by category,
/// largest first, shares rounded, the previous month alongside, and a drill-down whose entries add up to the line.
class FakeReportsRepository implements ReportsRepository {
  final List<_FakeEntry> _entries = [];
  bool failMonth = false;
  bool failTrend = false;
  bool failEntries = false;
  final List<DateTime> monthCalls = [];
  final List<({DateTime month, ReportKind kind, String? categoryId})>
  entryCalls = [];

  static String _key(DateTime m) =>
      '${m.year}-${m.month.toString().padLeft(2, '0')}';

  /// [amount] is this entry's contribution to its line (negative for a refund or reversal of spending).
  void add(
    DateTime month, {
    required ReportKind kind,
    required int amount,
    String? categoryId,
    String? categoryName,
    String description = 'Entry',
    String type = 'expense',
    String accountId = 'acc-1',
    String accountName = 'Bank',
    int day = 10,
  }) {
    _entries.add(
      _FakeEntry(
        id: 'e${_entries.length}',
        month: DateTime(month.year, month.month),
        kind: kind,
        amount: amount,
        categoryId: categoryId,
        categoryName: categoryName,
        description: description,
        type: type,
        accountId: accountId,
        accountName: accountName,
        day: day,
      ),
    );
  }

  Never _network() => throw const DataFailure(
    DataFailureCode.network,
    'Cannot reach FinPilot. Check your connection and try again.',
  );

  int _sum(DateTime m, ReportKind k) => _entries
      .where((e) => _key(e.month) == _key(m) && e.kind == k)
      .fold(0, (a, e) => a + e.amount);

  List<ReportLine> _lines(DateTime m, ReportKind k) {
    final total = _sum(m, k);
    final groups = <String?, List<_FakeEntry>>{};
    for (final e in _entries) {
      if (_key(e.month) == _key(m) && e.kind == k) {
        (groups[e.categoryId] ??= []).add(e);
      }
    }
    final lines = [
      for (final g in groups.entries)
        ReportLine(
          categoryId: g.key,
          name: g.value.first.categoryName,
          amount: Money(g.value.fold(0, (a, e) => a + e.amount)),
          sharePercent: total > 0
              ? (g.value.fold<int>(0, (a, e) => a + e.amount) * 100 / total)
                    .round()
              : 0,
          entryCount: g.value.length,
        ),
    ]..sort((a, b) => b.amount.amount.compareTo(a.amount.amount));
    return lines;
  }

  @override
  Future<MonthReport> month(DateTime month) async {
    monthCalls.add(month);
    if (failMonth) _network();
    final prev = DateTime(month.year, month.month - 1);
    final income = _sum(month, ReportKind.income);
    final spent = _sum(month, ReportKind.spending);
    return MonthReport(
      month: DateTime(month.year, month.month),
      income: Money(income),
      spent: Money(spent),
      net: Money(income - spent),
      previousIncome: Money(_sum(prev, ReportKind.income)),
      previousSpent: Money(_sum(prev, ReportKind.spending)),
      spending: _lines(month, ReportKind.spending),
      incomeSources: _lines(month, ReportKind.income),
    );
  }

  @override
  Future<List<TrendPoint>> trend(int months) async {
    if (failTrend) _network();
    final now = DateTime.now();
    return [
      for (var i = months - 1; i >= 0; i--)
        TrendPoint(
          month: DateTime(now.year, now.month - i),
          income: Money(
            _sum(DateTime(now.year, now.month - i), ReportKind.income),
          ),
          spent: Money(
            _sum(DateTime(now.year, now.month - i), ReportKind.spending),
          ),
        ),
    ];
  }

  @override
  Future<ReportEntries> entries({
    required DateTime month,
    required ReportKind kind,
    required String? categoryId,
  }) async {
    entryCalls.add((month: month, kind: kind, categoryId: categoryId));
    if (failEntries) _network();
    final picked = [
      for (final e in _entries)
        if (_key(e.month) == _key(month) &&
            e.kind == kind &&
            e.categoryId == categoryId)
          e,
    ]..sort((a, b) => b.day.compareTo(a.day));
    final shown = picked.take(reportEntryLimit).toList();
    return ReportEntries(
      total: Money(picked.fold(0, (a, e) => a + e.amount)),
      entryCount: picked.length,
      items: [
        for (final e in shown)
          ReportEntry(
            id: e.id,
            accountId: e.accountId,
            accountName: e.accountName,
            description: e.description,
            transactionType: e.type,
            date: DateTime(e.month.year, e.month.month, e.day),
            amount: Money(e.amount),
          ),
      ],
    );
  }
}

class _FakeEntry {
  _FakeEntry({
    required this.id,
    required this.month,
    required this.kind,
    required this.amount,
    required this.categoryId,
    required this.categoryName,
    required this.description,
    required this.type,
    required this.accountId,
    required this.accountName,
    required this.day,
  });

  final String id;
  final DateTime month;
  final ReportKind kind;
  final int amount;
  final String? categoryId;
  final String? categoryName;
  final String description;
  final String type;
  final String accountId;
  final String accountName;
  final int day;
}

/// Suggests categories the way the server does (from earlier categorised entries with the same description) but
/// reads the fake ledger, and applies an approved category through the same fake used for manual changes.
/// Tests can also add suggestions directly.
class FakeDetectionsRepository implements DetectionsRepository {
  final List<DetectedTransaction> items = [];
  bool failList = false;
  bool failConfirm = false;
  final List<({String id, String operationId, String accountId})> confirmed =
      [];
  final List<String> dismissed = [];
  MessageKeyStatus key = const MessageKeyStatus(enabled: true);
  int keysCreated = 0;
  final Map<String, MessageBalance> balances = {};

  @override
  Future<MessageBalance?> balanceCheck(String accountId) async =>
      balances[accountId];

  @override
  Future<MessageKeyStatus> keyStatus() async {
    if (failList) throw const DataFailure(DataFailureCode.network, 'Offline.');
    return key;
  }

  @override
  Future<String> createKey() async {
    keysCreated++;
    key = MessageKeyStatus(enabled: true, createdAt: DateTime(2026, 12, 2));
    return 'fpm_test-key-$keysCreated';
  }

  @override
  Future<void> setAutoAdd(DetectionSource source, String? accountId) async =>
      key = MessageKeyStatus(
        enabled: key.enabled,
        createdAt: key.createdAt,
        autoAdd: {source: ?accountId},
      );

  @override
  Future<void> revokeKey() async => key = const MessageKeyStatus(enabled: true);

  void add({
    required int amount,
    DetectionSource? source,
    String? counterparty = 'Market',
    bool incoming = false,
    DetectionStatus status = DetectionStatus.pending,
  }) => items.add(
    DetectedTransaction(
      id: 'det-${items.length + 1}',
      amount: Money(amount),
      isIncoming: incoming,
      counterparty: counterparty,
      detectedAt: DateTime(2026, 12, 2, 10),
      status: status,
      source: source,
    ),
  );

  void _set(String id, DetectionStatus status) {
    final i = items.indexWhere((x) => x.id == id);
    final o = items[i];
    items[i] = DetectedTransaction(
      id: o.id,
      amount: o.amount,
      isIncoming: o.isIncoming,
      counterparty: o.counterparty,
      detectedAt: o.detectedAt,
      status: status,
      source: o.source,
    );
  }

  @override
  Future<List<DetectedTransaction>> list(DetectionStatus status) async {
    if (failList) throw const DataFailure(DataFailureCode.network, 'Offline.');
    return [
      for (final x in items)
        if (x.status == status) x,
    ];
  }

  @override
  Future<void> confirm({
    required String id,
    required String operationId,
    required String accountId,
    String? categoryId,
  }) async {
    if (failConfirm) {
      throw const DataFailure(DataFailureCode.network, 'Offline.');
    }
    confirmed.add((id: id, operationId: operationId, accountId: accountId));
    _set(id, DetectionStatus.confirmed);
  }

  @override
  Future<void> dismiss(String id) async {
    dismissed.add(id);
    _set(id, DetectionStatus.dismissed);
  }
}

class FakeAiRepository implements AiRepository {
  FakeAiRepository(this.ledger);

  final FakeLedger ledger;
  final List<_FakeSuggestion> _items = [];
  int _seq = 0;
  bool failList = false;
  bool failFind = false;
  bool failDecide = false;
  final List<({String id, bool approve, String? categoryId})> decisions = [];
  int findCalls = 0;
  final List<_FakeSuggestion> _toFind = [];

  /// A suggestion that already exists.
  void add({
    required String description,
    required int amount,
    required String suggestedCategoryId,
    required String suggestedCategoryName,
    int confidence = 75,
    String reason =
        'You put all 3 earlier entries described as "Market" in Food.',
    int evidence = 3,
    SuggestionStatus status = SuggestionStatus.pending,
    bool stale = false,
    bool income = false,
    String? appliedCategoryName,
  }) => _items.add(
    _build(
      description: description,
      amount: amount,
      categoryId: suggestedCategoryId,
      categoryName: suggestedCategoryName,
      confidence: confidence,
      reason: reason,
      evidence: evidence,
      status: status,
      stale: stale,
      income: income,
      appliedName: appliedCategoryName,
    ),
  );

  /// A suggestion that only appears when the person asks the AI Manager to look.
  void addWhenFound({
    required String description,
    required int amount,
    required String suggestedCategoryId,
    required String suggestedCategoryName,
  }) => _toFind.add(
    _build(
      description: description,
      amount: amount,
      categoryId: suggestedCategoryId,
      categoryName: suggestedCategoryName,
      confidence: 75,
      reason:
          'You put all 3 earlier entries described as "$description" in $suggestedCategoryName.',
      evidence: 3,
      status: SuggestionStatus.pending,
      stale: false,
      income: false,
      appliedName: null,
    ),
  );

  _FakeSuggestion _build({
    required String description,
    required int amount,
    required String categoryId,
    required String categoryName,
    required int confidence,
    required String reason,
    required int evidence,
    required SuggestionStatus status,
    required bool stale,
    required bool income,
    required String? appliedName,
  }) => _FakeSuggestion(
    id: 'sug-${++_seq}',
    status: status,
    description: description,
    amount: amount,
    categoryId: categoryId,
    categoryName: categoryName,
    confidence: confidence,
    reason: reason,
    evidence: evidence,
    stale: stale,
    income: income,
    appliedName: appliedName,
  );

  Never _network() => throw const DataFailure(
    DataFailureCode.network,
    'Cannot reach FinPilot. Check your connection and try again.',
  );

  /// Review findings the fake returns (the same for every week). The week itself is worked out from today, as the
  /// database does: Monday to Sunday, the latest finished week by default.
  List<Finding> reviewFindings = const [];
  bool failReview = false;
  final List<DateTime?> reviewCalls = [];

  static DateTime _monday(DateTime d) =>
      DateTime(d.year, d.month, d.day - (d.weekday - 1));

  @override
  Future<WeeklyReview> weeklyReview(DateTime? weekStart) async {
    reviewCalls.add(weekStart);
    if (failReview) _network();
    final now = DateTime.now();
    final latest = _monday(
      DateTime(now.year, now.month, now.day),
    ).subtract(const Duration(days: 7));
    final start = weekStart == null ? latest : _monday(weekStart);
    if (start.isAfter(latest)) {
      throw const DataFailure(
        DataFailureCode.validation,
        'Choose a week that has finished.',
      );
    }
    final end = start.add(const Duration(days: 6));
    return WeeklyReview(
      weekStart: start,
      weekEnd: end,
      title: 'Week of ${start.day}/${start.month} to ${end.day}/${end.month}',
      isLatest: start == latest,
      previousWeekStart: start.subtract(const Duration(days: 7)),
      nextWeekStart: start == latest
          ? null
          : start.add(const Duration(days: 7)),
      dataThrough: null,
      entryCount: reviewFindings.length,
      findings: reviewFindings,
    );
  }

  @override
  Future<int> findSuggestions() async {
    findCalls++;
    if (failFind) _network();
    final n = _toFind.length;
    _items.addAll(_toFind);
    _toFind.clear();
    return n;
  }

  @override
  Future<List<AiSuggestion>> suggestions(SuggestionStatus status) async {
    if (failList) _network();
    return [
      for (final s in _items)
        if (s.status == status) s.toModel(),
    ];
  }

  @override
  Future<DecisionResult> decide({
    required String suggestionId,
    required bool approve,
    String? categoryId,
  }) async {
    decisions.add((id: suggestionId, approve: approve, categoryId: categoryId));
    if (failDecide) _network();
    final s = _items.firstWhere((x) => x.id == suggestionId);
    if (!approve) {
      s.status = SuggestionStatus.dismissed;
      return DecisionResult.dismissed;
    }
    if (s.stale) {
      s.status = SuggestionStatus.expired;
      return DecisionResult.expired;
    }
    final chosen = categoryId ?? s.categoryId;
    s.status = SuggestionStatus.approved;
    s.appliedName = ledger.categoryList
        .where((c) => c.id == chosen)
        .map((c) => c.name)
        .followedBy([s.categoryName])
        .first;
    return DecisionResult.approved;
  }
}

class _FakeSuggestion {
  _FakeSuggestion({
    required this.id,
    required this.status,
    required this.description,
    required this.amount,
    required this.categoryId,
    required this.categoryName,
    required this.confidence,
    required this.reason,
    required this.evidence,
    required this.stale,
    required this.income,
    required this.appliedName,
  });

  final String id;
  SuggestionStatus status;
  final String description;
  final int amount;
  final String categoryId;
  final String categoryName;
  final int confidence;
  final String reason;
  final int evidence;
  final bool stale;
  final bool income;
  String? appliedName;

  AiSuggestion toModel() => AiSuggestion(
    id: id,
    status: status,
    entry: SuggestedEntry(
      id: 'tx-$id',
      description: description,
      transactionType: income ? 'income' : 'expense',
      amount: Money(amount),
      date: DateTime(2026, 12, 2),
      accountName: 'Bank',
    ),
    suggestedCategoryId: categoryId,
    suggestedCategoryName: categoryName,
    confidence: confidence,
    reason: reason,
    evidenceCount: evidence,
    isStale: stale && status == SuggestionStatus.pending,
    appliedCategoryName: appliedName,
  );
}

/// A ledger plus all repositories wired to it.
class FakePushService implements PushService {
  bool available = false;
  PushPermission permission = PushPermission.granted;
  String? token = 'device-token-aaaaaaaaaaaaaaaaaaaa';
  bool forgotten = false;
  int permissionRequests = 0;
  final refreshes = StreamController<String>.broadcast();

  @override
  bool get isAvailable => available;

  @override
  Future<PushPermission> requestPermission() async {
    permissionRequests++;
    return permission;
  }

  @override
  Future<String?> currentToken() async => token;

  @override
  Stream<String> get tokenRefreshes => refreshes.stream;

  @override
  Future<void> forgetToken() async => forgotten = true;

  final tapped = StreamController<PushTap>.broadcast();
  PushTap? startedBy;

  @override
  Stream<PushTap> get taps => tapped.stream;

  @override
  Future<PushTap?> launchTap() async => startedBy;
}

class FakePushRepository implements PushRepository {
  final List<String> registered = [];
  final List<String> unregistered = [];
  bool failRegister = false;
  bool failUnregister = false;

  @override
  Future<void> register(String token) async {
    if (failRegister) {
      throw const DataFailure(
        DataFailureCode.network,
        'Cannot reach FinPilot.',
      );
    }
    registered.add(token);
  }

  @override
  Future<void> unregister(String token) async {
    if (failUnregister) {
      throw const DataFailure(
        DataFailureCode.network,
        'Cannot reach FinPilot.',
      );
    }
    unregistered.add(token);
  }
}

class FakePushChoiceStore implements PushChoiceStore {
  bool value = false;

  @override
  Future<bool> read() async => value;

  @override
  Future<void> write(bool enabled) async => value = enabled;
}

class LedgerFixture {
  LedgerFixture() {
    accounts = FakeAccountsRepository(ledger);
    transactions = FakeTransactionsRepository(ledger);
    reconciliation = FakeReconciliationRepository(ledger);
    imports = FakeImportRepository(ledger);
    budgets = FakeBudgetRepository(ledger);
    recurring = FakeRecurringRepository(ledger);
    goals = FakeGoalsRepository(ledger);
    debts = FakeDebtsRepository(ledger);
    ai = FakeAiRepository(ledger);
  }

  final detections = FakeDetectionsRepository();

  void accountsRepoFail(bool fail) => accounts.failList = fail;

  final ledger = FakeLedger();
  late final FakeAccountsRepository accounts;
  late final FakeTransactionsRepository transactions;
  late final FakeReconciliationRepository reconciliation;
  late final FakeImportRepository imports;
  late final FakeBudgetRepository budgets;
  late final FakeRecurringRepository recurring;
  late final FakeGoalsRepository goals;
  late final FakeDebtsRepository debts;
  late final FakeAiRepository ai;
  final notifications = FakeNotificationsRepository();
  final pushService = FakePushService();
  final pushRepository = FakePushRepository();
  final pushStore = FakePushChoiceStore();
  final reports = FakeReportsRepository();
  final picker = FakeCsvFilePicker();
  final connectivity = FakeConnectivity();
  final outboxStore = InMemoryOutboxStore();
}
