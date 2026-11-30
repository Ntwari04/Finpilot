import '../../../shared/money/money.dart';
import 'account.dart';

abstract class AccountsRepository {
  /// The signed-in user's active accounts with their calculated balances, oldest first.
  Future<List<Account>> list();

  /// Creates an account and returns its id. The opening balance is fixed at creation; later changes go
  /// through ledger entries or reconciliation.
  Future<String> create({
    required String name,
    required AccountType type,
    required Money openingBalance,
    String? provider,
  });

  /// Archives an account. Its history is kept.
  Future<void> archive(String accountId);
}
