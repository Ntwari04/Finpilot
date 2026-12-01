import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../../../core/errors/data_failure.dart';
import '../../../shared/money/money.dart';
import '../domain/ledger.dart';
import '../domain/transactions_repository.dart';

/// How long a posting or transfer may take before it is treated as a connection problem.
const kWriteTimeout = Duration(seconds: 20);

class SupabaseTransactionsRepository implements TransactionsRepository {
  SupabaseTransactionsRepository(this._client);

  final sb.SupabaseClient _client;

  static const _columns =
      'id, account_id, category_id, transaction_type, amount, description, transaction_date, '
      'reversal_of_id, signed_amount, is_reversed, transfer_id, counterpart_account_id';

  @override
  Future<LedgerPage> page({
    String? accountId,
    LedgerCursor? after,
    int limit = 30,
  }) async {
    try {
      var query = _client.from('ledger_entries').select(_columns);
      if (accountId != null) query = query.eq('account_id', accountId);
      if (after != null) query = query.or(keysetFilter(after));

      final rows = await query
          .order('transaction_date', ascending: false)
          .order('id', ascending: false)
          .limit(limit + 1);

      final entries = rows.map(LedgerEntry.fromRow).toList();
      final hasMore = entries.length > limit;
      return LedgerPage(
        entries: hasMore ? entries.sublist(0, limit) : entries,
        hasMore: hasMore,
      );
    } catch (e) {
      throw mapDataError(e);
    }
  }

  /// PostgREST filter for "strictly after [cursor]" in (transaction_date desc, id desc) order.
  /// The timestamp is normalised to UTC with a `Z` suffix so no `+` has to survive URL encoding.
  static String keysetFilter(LedgerCursor cursor) {
    final date = DateTime.parse(cursor.dateRaw).toUtc().toIso8601String();
    return 'transaction_date.lt."$date",'
        'and(transaction_date.eq."$date",id.lt.${cursor.id})';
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
  }) async {
    try {
      // A timeout counts as a connection problem. The request may still reach the server, which is safe: the
      // same operation id is sent again later and recorded once.
      await _client
          .rpc(
            'post_transaction',
            params: {
              'p_operation_id': operationId,
              'p_account_id': accountId,
              'p_amount': amount.amount,
              'p_transaction_type': type.dbValue,
              'p_description': _blankToNull(description),
              'p_transaction_date': date.toUtc().toIso8601String(),
              'p_category_id': categoryId,
            },
          )
          .timeout(kWriteTimeout);
    } catch (e) {
      throw mapDataError(e);
    }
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
    try {
      await _client
          .rpc(
            'create_account_transfer',
            params: {
              'p_operation_id': operationId,
              'p_from_account_id': fromAccountId,
              'p_to_account_id': toAccountId,
              'p_amount': amount.amount,
              'p_description': _blankToNull(description),
              'p_transaction_date': date.toUtc().toIso8601String(),
            },
          )
          .timeout(kWriteTimeout);
    } catch (e) {
      throw mapDataError(e);
    }
  }

  @override
  Future<void> reverse({
    required String operationId,
    required String transactionId,
    required String reason,
  }) async {
    try {
      await _client.rpc(
        'reverse_transaction',
        params: {
          'p_operation_id': operationId,
          'p_transaction_id': transactionId,
          'p_reason': reason.trim(),
        },
      );
    } catch (e) {
      throw mapDataError(e);
    }
  }

  @override
  Future<void> reverseTransfer({
    required String operationId,
    required String transferId,
    required String reason,
  }) async {
    try {
      await _client.rpc(
        'reverse_transfer',
        params: {
          'p_operation_id': operationId,
          'p_transfer_id': transferId,
          'p_reason': reason.trim(),
        },
      );
    } catch (e) {
      throw mapDataError(e);
    }
  }

  @override
  Future<void> setCategory({
    required String transactionId,
    String? categoryId,
  }) async {
    try {
      await _client.rpc(
        'set_transaction_category',
        params: {
          'p_transaction_id': transactionId,
          'p_category_id': categoryId,
        },
      );
    } catch (e) {
      throw mapDataError(e);
    }
  }

  @override
  Future<List<Category>> categories() async {
    try {
      final rows = await _client
          .from('categories')
          .select('id, name, category_type')
          .order('name');
      return rows.map(Category.fromRow).toList();
    } catch (e) {
      throw mapDataError(e);
    }
  }

  static String? _blankToNull(String? text) {
    final trimmed = text?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }
}
