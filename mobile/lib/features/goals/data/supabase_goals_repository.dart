import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../../../core/errors/data_failure.dart';
import '../../../shared/money/money.dart';
import '../domain/savings_goal.dart';

class SupabaseGoalsRepository implements GoalsRepository {
  SupabaseGoalsRepository(this._client);

  final sb.SupabaseClient _client;

  static String _date(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } catch (e) {
      throw mapDataError(e);
    }
  }

  @override
  Future<GoalsOverview> overview() => _guard(() async {
    final result = await _client.rpc('get_savings_goals');
    return GoalsOverview.fromJson(Map<String, dynamic>.from(result as Map));
  });

  @override
  Future<List<GoalContribution>> contributions(String goalId) =>
      _guard(() async {
        final result = await _client.rpc(
          'get_goal_contributions',
          params: {'p_goal_id': goalId},
        );
        return [
          for (final c in (result as List))
            GoalContribution.fromJson(Map<String, dynamic>.from(c as Map)),
        ];
      });

  @override
  Future<List<LinkableTransfer>> linkableTransfers(String goalId) =>
      _guard(() async {
        final result = await _client.rpc(
          'get_linkable_transfers',
          params: {'p_goal_id': goalId},
        );
        return [
          for (final t in (result as List))
            LinkableTransfer.fromJson(Map<String, dynamic>.from(t as Map)),
        ];
      });

  @override
  Future<String> create({
    required String name,
    required Money target,
    DateTime? targetDate,
    String? accountId,
  }) => _guard(() async {
    final id = await _client.rpc(
      'create_savings_goal',
      params: {
        'p_name': name,
        'p_target_amount': target.amount,
        'p_target_date': targetDate == null ? null : _date(targetDate),
        'p_account_id': accountId,
      },
    );
    return id as String;
  });

  @override
  Future<void> update({
    required String id,
    required String name,
    required Money target,
    DateTime? targetDate,
    String? accountId,
  }) => _guard(
    () => _client.rpc(
      'update_savings_goal',
      params: {
        'p_id': id,
        'p_name': name,
        'p_target_amount': target.amount,
        'p_target_date': targetDate == null ? null : _date(targetDate),
        'p_account_id': accountId,
      },
    ),
  );

  @override
  Future<void> setArchived(String id, {required bool archived}) => _guard(
    () => _client.rpc(
      'set_goal_archived',
      params: {'p_id': id, 'p_archived': archived},
    ),
  );

  @override
  Future<void> addContribution({
    required String operationId,
    required String goalId,
    required ContributionKind kind,
    required Money amount,
    required DateTime date,
    String? note,
    String? transactionId,
  }) => _guard(
    () => _client.rpc(
      'add_goal_contribution',
      params: {
        'p_operation_id': operationId,
        'p_goal_id': goalId,
        'p_kind': kind.dbValue,
        'p_amount': amount.amount,
        'p_contributed_on': _date(date),
        'p_note': (note?.trim().isEmpty ?? true) ? null : note!.trim(),
        'p_transaction_id': transactionId,
      },
    ),
  );
}
