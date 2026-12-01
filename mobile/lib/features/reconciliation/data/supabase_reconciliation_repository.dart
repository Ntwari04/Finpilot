import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../../../core/errors/data_failure.dart';
import '../../../shared/money/money.dart';
import '../domain/reconciliation.dart';

/// The only balance source the app offers today is the person's own check. Statement and provider
/// sources arrive with CSV import and provider connections; SMS is never accepted.
const _userSource = 'user_verified';

class SupabaseReconciliationRepository implements ReconciliationRepository {
  SupabaseReconciliationRepository(this._client);

  final sb.SupabaseClient _client;

  @override
  Future<ReconciliationPreview> preview({
    required String accountId,
    required Money observed,
  }) async {
    try {
      final rows = await _client.rpc(
        'preview_reconciliation',
        params: {
          'p_account_id': accountId,
          'p_observed_balance': observed.amount,
          'p_source': _userSource,
        },
      );
      final list = rows as List;
      if (list.isEmpty) {
        throw const DataFailure(
          DataFailureCode.unknown,
          'Something went wrong. Please try again.',
        );
      }
      return ReconciliationPreview.fromRow(
        Map<String, dynamic>.from(list.first as Map),
      );
    } catch (e) {
      throw mapDataError(e);
    }
  }

  @override
  Future<void> confirm({
    required String operationId,
    required String accountId,
    required Money observed,
    required Money expectedCalculated,
    String? reference,
  }) async {
    try {
      final trimmed = reference?.trim();
      await _client.rpc(
        'reconcile_account',
        params: {
          'p_operation_id': operationId,
          'p_account_id': accountId,
          'p_observed_balance': observed.amount,
          'p_source': _userSource,
          'p_source_reference': (trimmed == null || trimmed.isEmpty)
              ? null
              : trimmed,
          'p_expected_calculated_balance': expectedCalculated.amount,
        },
      );
    } catch (e) {
      throw mapDataError(e);
    }
  }

  @override
  Future<List<ReconciliationRun>> history(String accountId) async {
    try {
      final rows = await _client
          .from('reconciliation_runs')
          .select(
            'id, source, source_reference, calculated_balance, observed_balance, difference, status, created_at',
          )
          .eq('account_id', accountId)
          .order('created_at', ascending: false)
          .limit(100);
      return rows.map(ReconciliationRun.fromRow).toList();
    } catch (e) {
      throw mapDataError(e);
    }
  }
}
