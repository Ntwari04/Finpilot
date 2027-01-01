import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../../../core/errors/data_failure.dart';
import '../domain/detected_transaction.dart';

class SupabaseDetectionsRepository implements DetectionsRepository {
  SupabaseDetectionsRepository(this._client);

  final sb.SupabaseClient _client;

  Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } catch (e) {
      throw mapDataError(e);
    }
  }

  @override
  Future<List<DetectedTransaction>> list(DetectionStatus status) =>
      _guard(() async {
        final result = await _client.rpc(
          'get_detected_transactions',
          params: {'p_status': status.dbValue},
        );
        return [
          for (final row in (result as List))
            DetectedTransaction.fromJson(Map<String, dynamic>.from(row as Map)),
        ];
      });

  @override
  Future<void> confirm({
    required String id,
    required String operationId,
    required String accountId,
    String? categoryId,
  }) => _guard(() async {
    await _client.rpc(
      'confirm_detected_transaction',
      params: {
        'p_id': id,
        'p_operation_id': operationId,
        'p_account_id': accountId,
        'p_category_id': categoryId,
      },
    );
  });

  @override
  Future<void> dismiss(String id) => _guard(() async {
    await _client.rpc('dismiss_detected_transaction', params: {'p_id': id});
  });

  @override
  Future<MessageKeyStatus> keyStatus() => _guard(() async {
    final result = await _client.rpc('get_message_key_status');
    return MessageKeyStatus.fromJson(Map<String, dynamic>.from(result as Map));
  });

  @override
  Future<MessageBalance?> balanceCheck(String accountId) => _guard(() async {
    final result = await _client.rpc(
      'get_message_balance_check',
      params: {'p_account_id': accountId},
    );
    return result == null
        ? null
        : MessageBalance.fromJson(Map<String, dynamic>.from(result as Map));
  });

  @override
  Future<String> createKey() =>
      _guard(() async => await _client.rpc('create_message_key') as String);

  @override
  Future<void> revokeKey() => _guard(() async {
    await _client.rpc('revoke_message_key');
  });

  @override
  Future<void> setAutoAdd(DetectionSource source, String? accountId) =>
      _guard(() async {
        await _client.rpc(
          'set_message_auto_add',
          params: {'p_source': source.dbValue, 'p_account_id': accountId},
        );
      });
}
