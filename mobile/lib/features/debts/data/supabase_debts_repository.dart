import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../../../core/errors/data_failure.dart';
import '../../../shared/money/money.dart';
import '../domain/debt.dart';

class SupabaseDebtsRepository implements DebtsRepository {
  SupabaseDebtsRepository(this._client);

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

  static String? _clean(String? text) {
    final t = text?.trim() ?? '';
    return t.isEmpty ? null : t;
  }

  @override
  Future<DebtsOverview> overview() => _guard(() async {
    final result = await _client.rpc('get_debts');
    return DebtsOverview.fromJson(Map<String, dynamic>.from(result as Map));
  });

  @override
  Future<List<DebtPayment>> payments(String debtId) => _guard(() async {
    final result = await _client.rpc(
      'get_debt_payments',
      params: {'p_debt_id': debtId},
    );
    return [
      for (final p in (result as List))
        DebtPayment.fromJson(Map<String, dynamic>.from(p as Map)),
    ];
  });

  @override
  Future<String> create({
    required String name,
    String? creditor,
    required Money startingBalance,
    Money? minimumPayment,
    int? dueDay,
  }) => _guard(() async {
    final id = await _client.rpc(
      'create_debt',
      params: {
        'p_name': name,
        'p_creditor': _clean(creditor),
        'p_starting_balance': startingBalance.amount,
        'p_minimum_payment': minimumPayment?.amount,
        'p_due_day': dueDay,
      },
    );
    return id as String;
  });

  @override
  Future<void> update({
    required String id,
    required String name,
    String? creditor,
    required Money startingBalance,
    Money? minimumPayment,
    int? dueDay,
  }) => _guard(
    () => _client.rpc(
      'update_debt',
      params: {
        'p_id': id,
        'p_name': name,
        'p_creditor': _clean(creditor),
        'p_starting_balance': startingBalance.amount,
        'p_minimum_payment': minimumPayment?.amount,
        'p_due_day': dueDay,
      },
    ),
  );

  @override
  Future<void> setArchived(String id, {required bool archived}) => _guard(
    () => _client.rpc(
      'set_debt_archived',
      params: {'p_id': id, 'p_archived': archived},
    ),
  );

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
  }) => _guard(
    () => _client.rpc(
      'record_debt_payment',
      params: {
        'p_operation_id': operationId,
        'p_debt_id': debtId,
        'p_account_id': accountId,
        'p_principal': principal.amount,
        'p_interest': interest.amount,
        'p_fee': fee.amount,
        'p_paid_on': _date(date),
        'p_note': _clean(note),
      },
    ),
  );
}
