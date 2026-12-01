import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../../../core/errors/data_failure.dart';
import '../../../shared/money/money.dart';
import '../domain/budget.dart';

class SupabaseBudgetRepository implements BudgetRepository {
  SupabaseBudgetRepository(this._client);

  final sb.SupabaseClient _client;

  static String _date(DateTime month) {
    final first = firstOfMonth(month);
    return '${first.year.toString().padLeft(4, '0')}-${first.month.toString().padLeft(2, '0')}-01';
  }

  @override
  Future<BudgetStatus> status(DateTime month) async {
    try {
      final result = await _client.rpc(
        'get_budget_status',
        params: {'p_month': _date(month)},
      );
      return BudgetStatus.fromJson(Map<String, dynamic>.from(result as Map));
    } catch (e) {
      throw mapDataError(e);
    }
  }

  @override
  Future<void> setAllocation({
    required DateTime month,
    required String categoryId,
    required Money amount,
  }) async {
    try {
      await _client.rpc(
        'set_budget_allocation',
        params: {
          'p_month': _date(month),
          'p_category_id': categoryId,
          'p_amount': amount.amount,
        },
      );
    } catch (e) {
      throw mapDataError(e);
    }
  }

  @override
  Future<void> setMode({
    required DateTime month,
    required BudgetMode mode,
    Money? plannedIncome,
  }) async {
    try {
      await _client.rpc(
        'set_budget_mode',
        params: {
          'p_month': _date(month),
          'p_mode': mode.dbValue,
          'p_planned_income': mode == BudgetMode.planning
              ? plannedIncome?.amount
              : null,
        },
      );
    } catch (e) {
      throw mapDataError(e);
    }
  }
}
