import '../../../shared/money/money.dart';
import 'ledger.dart';

/// Every write carries an `operationId`: a UUID the client generates once per user intent. Sending the same
/// id again (after a dropped connection, say) returns the original result instead of posting twice.
abstract class TransactionsRepository {
  /// One page of entries, newest first, optionally for a single account.
  Future<LedgerPage> page({String? accountId, LedgerCursor? after, int limit});

  Future<void> post({
    required String operationId,
    required String accountId,
    required Money amount,
    required TransactionType type,
    required DateTime date,
    String? description,
    String? categoryId,
  });

  Future<void> transfer({
    required String operationId,
    required String fromAccountId,
    required String toAccountId,
    required Money amount,
    required DateTime date,
    String? description,
  });

  /// Adds a linked reversal entry. The original is never edited or removed.
  Future<void> reverse({
    required String operationId,
    required String transactionId,
    required String reason,
  });

  /// Reverses both legs of a transfer in one step, or neither. The originals are kept.
  Future<void> reverseTransfer({
    required String operationId,
    required String transferId,
    required String reason,
  });

  /// Changes the category of an entry (or clears it with null). The ledger is not edited: the change is added to
  /// a history, and budgets use the latest one.
  Future<void> setCategory({required String transactionId, String? categoryId});

  /// System categories plus the user's own.
  Future<List<Category>> categories();
}
