import '../../../shared/money/money.dart';

enum AccountType {
  bank('bank', 'Bank'),
  mobileMoney('mobile_money', 'Mobile money'),
  cash('cash', 'Cash'),
  savings('savings', 'Savings'),
  investment('investment', 'Investment'),
  creditCard('credit_card', 'Credit card'),
  other('other', 'Other');

  const AccountType(this.dbValue, this.label);

  final String dbValue;
  final String label;

  static AccountType fromDb(String? value) => AccountType.values.firstWhere(
    (t) => t.dbValue == value,
    orElse: () => AccountType.other,
  );
}

/// An active account with its ledger-calculated balance.
///
/// The balance always comes from the database (`account_balances`); the app never adds up transactions
/// itself, so every screen shows the same number.
class Account {
  const Account({
    required this.id,
    required this.name,
    required this.type,
    required this.balance,
    required this.openingBalance,
    required this.isOverdrawn,
    this.provider,
    this.creditLimit,
    this.dueDay,
  });

  final String id;
  final String name;
  final AccountType type;
  final String? provider;
  final Money balance;
  final Money openingBalance;
  final bool isOverdrawn;

  /// Credit cards only.
  final Money? creditLimit;
  final int? dueDay;

  bool get isCard => type == AccountType.creditCard;

  /// What is owed on a card: the balance below zero, as a positive amount.
  Money get owed => -balance;

  /// The limit less what is owed, or null when no limit was entered.
  Money? get availableCredit =>
      creditLimit == null ? null : creditLimit! - owed;

  /// Builds an account from an `account_balances` row and the matching `financial_accounts` row.
  factory Account.fromRows({
    required Map<String, dynamic> balance,
    required Map<String, dynamic> details,
  }) {
    return Account(
      id: balance['account_id'] as String,
      name: (balance['name'] as String?) ?? '',
      type: AccountType.fromDb(details['account_type'] as String?),
      provider: details['provider'] as String?,
      creditLimit: details['credit_limit'] == null
          ? null
          : Money(_asInt(details['credit_limit'])),
      dueDay: details['due_day'] == null ? null : _asInt(details['due_day']),
      balance: Money(_asInt(balance['current_balance'])),
      openingBalance: Money(_asInt(balance['opening_balance'])),
      isOverdrawn: balance['is_overdrawn'] as bool? ?? false,
    );
  }

  static int _asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value) ?? num.parse(value).toInt();
    return 0;
  }
}
