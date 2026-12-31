import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../../../core/errors/data_failure.dart';
import '../../../shared/money/money.dart';
import '../domain/account.dart';
import '../domain/accounts_repository.dart';

class SupabaseAccountsRepository implements AccountsRepository {
  SupabaseAccountsRepository(this._client);

  final sb.SupabaseClient _client;

  @override
  Future<List<Account>> list() async {
    try {
      final results = await Future.wait([
        _client
            .from('account_balances')
            .select(
              'account_id, name, current_balance, opening_balance, is_overdrawn',
            ),
        _client
            .from('financial_accounts')
            .select(
              'id, account_type, provider, created_at, credit_limit, due_day',
            )
            .eq('is_active', true)
            .order('created_at'),
      ]);
      final balances = {
        for (final row in results[0]) row['account_id'] as String: row,
      };
      final accounts = <Account>[];
      for (final details in results[1]) {
        final balance = balances[details['id'] as String];
        if (balance == null) continue;
        accounts.add(Account.fromRows(balance: balance, details: details));
      }
      return accounts;
    } catch (e) {
      throw mapDataError(e);
    }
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
    final userId = _client.auth.currentUser?.id;
    if (userId == null) {
      throw const DataFailure(
        DataFailureCode.unknown,
        'You are signed out. Sign in and try again.',
      );
    }
    try {
      final trimmedProvider = provider?.trim();
      final row = await _client
          .from('financial_accounts')
          .insert({
            'user_id': userId,
            'name': name.trim(),
            'account_type': type.dbValue,
            'provider': (trimmedProvider == null || trimmedProvider.isEmpty)
                ? null
                : trimmedProvider,
            'opening_balance': openingBalance.amount,
            if (type == AccountType.creditCard) ...{
              'credit_limit': creditLimit?.amount,
              'due_day': dueDay,
            },
            'currency': Money.currencyCode,
          })
          .select('id')
          .single();
      return row['id'] as String;
    } catch (e) {
      throw mapDataError(e);
    }
  }

  @override
  Future<void> update({
    required String accountId,
    required String name,
    required AccountType type,
    String? provider,
    Money? creditLimit,
    int? dueDay,
  }) async {
    try {
      await _client.rpc(
        'update_account',
        params: {
          'p_account_id': accountId,
          'p_name': name.trim(),
          'p_provider': provider?.trim(),
          'p_account_type': type.dbValue,
          'p_credit_limit': creditLimit?.amount,
          'p_due_day': dueDay,
        },
      );
    } catch (e) {
      throw mapDataError(e);
    }
  }

  @override
  Future<void> archive(String accountId) async {
    try {
      await _client
          .from('financial_accounts')
          .update({'is_active': false})
          .eq('id', accountId);
    } catch (e) {
      throw mapDataError(e);
    }
  }
}
