import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../../../core/errors/data_failure.dart';
import '../../../shared/money/money.dart';
import '../../budgets/domain/budget.dart';
import '../../transactions/data/supabase_transactions_repository.dart'
    show kWriteTimeout;
import '../domain/recurring.dart';

class SupabaseRecurringRepository implements RecurringRepository {
  SupabaseRecurringRepository(this._client);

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
  Future<RecurringOverview> overview() => _guard(() async {
    final result = await _client.rpc('get_recurring_overview');
    return RecurringOverview.fromJson(Map<String, dynamic>.from(result as Map));
  });

  @override
  Future<MonthSchedule> monthSchedule(DateTime month) => _guard(() async {
    final result = await _client.rpc(
      'get_month_schedule',
      params: {'p_month': _date(firstOfMonth(month))},
    );
    return MonthSchedule.fromJson(Map<String, dynamic>.from(result as Map));
  });

  @override
  Future<String> create({
    required RecurringKind kind,
    required String name,
    required Money amount,
    required RecurringFrequency frequency,
    required DateTime startDate,
    String? accountId,
    String? categoryId,
  }) => _guard(() async {
    final id = await _client.rpc(
      'create_recurring_item',
      params: {
        'p_kind': kind.dbValue,
        'p_name': name,
        'p_amount': amount.amount,
        'p_frequency': frequency.dbValue,
        'p_start_date': _date(startDate),
        'p_account_id': accountId,
        'p_category_id': categoryId,
      },
    );
    return id as String;
  });

  @override
  Future<void> update({
    required String id,
    required String name,
    required Money amount,
    required RecurringFrequency frequency,
    required DateTime startDate,
    String? accountId,
    String? categoryId,
  }) => _guard(
    () => _client.rpc(
      'update_recurring_item',
      params: {
        'p_id': id,
        'p_name': name,
        'p_amount': amount.amount,
        'p_frequency': frequency.dbValue,
        'p_start_date': _date(startDate),
        'p_account_id': accountId,
        'p_category_id': categoryId,
      },
    ),
  );

  @override
  Future<void> setStatus(String id, RecurringStatus status) => _guard(
    () => _client.rpc(
      'set_recurring_status',
      params: {'p_id': id, 'p_status': status.dbValue},
    ),
  );

  @override
  Future<void> setSkipped(String occurrenceId, {required bool skipped}) =>
      _guard(
        () => _client.rpc(
          'set_occurrence_skipped',
          params: {'p_occurrence_id': occurrenceId, 'p_skipped': skipped},
        ),
      );

  @override
  Future<void> recordPayment({
    required String operationId,
    required String occurrenceId,
    required String accountId,
    required Money amount,
    required DateTime date,
    String? description,
  }) => _guard(
    () => _client
        .rpc(
          'record_recurring_payment',
          params: {
            'p_operation_id': operationId,
            'p_occurrence_id': occurrenceId,
            'p_account_id': accountId,
            'p_amount': amount.amount,
            'p_transaction_date': date.toUtc().toIso8601String(),
            'p_description': (description?.trim().isEmpty ?? true)
                ? null
                : description!.trim(),
          },
        )
        .timeout(kWriteTimeout),
  );
}
