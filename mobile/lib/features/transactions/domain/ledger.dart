import '../../../shared/money/money.dart';

enum TransactionType {
  income('income', 'Income'),
  expense('expense', 'Expense'),
  transferIn('transfer_in', 'Transfer in'),
  transferOut('transfer_out', 'Transfer out'),
  refund('refund', 'Refund'),
  fee('fee', 'Fee'),
  interest('interest', 'Interest'),
  reconciliationAdjustment('reconciliation_adjustment', 'Balance adjustment'),
  reversal('reversal', 'Reversal');

  const TransactionType(this.dbValue, this.label);

  final String dbValue;
  final String label;

  /// Kinds a person can record by hand. Transfers, adjustments and reversals have their own flows.
  static const postable = [income, expense, refund, fee, interest];

  /// Whether the category list for this kind is income or expense categories.
  bool get usesIncomeCategories => this == income || this == interest;

  /// Kinds that can be reversed from the activity list. Transfer legs cannot be reversed individually.
  bool get isReversible =>
      this != transferIn && this != transferOut && this != reversal;

  static TransactionType fromDb(String? value) =>
      TransactionType.values.firstWhere(
        (t) => t.dbValue == value,
        orElse: () => TransactionType.expense,
      );
}

/// One posted ledger entry as shown in the activity list.
///
/// [signedAmount] is computed by the database (`ledger_entries.signed_amount`): the effect on the account
/// balance, already taking reversals and adjustment direction into account.
class LedgerEntry {
  const LedgerEntry({
    required this.id,
    required this.accountId,
    required this.type,
    required this.amount,
    required this.signedAmount,
    required this.date,
    required this.dateRaw,
    required this.isReversed,
    this.description,
    this.categoryId,
    this.reversalOfId,
    this.transferId,
    this.counterpartAccountId,
  });

  final String id;
  final String accountId;
  final TransactionType type;
  final Money amount;
  final Money signedAmount;
  final DateTime date;

  /// The timestamp exactly as the server sent it; used as the paging cursor so no precision is lost.
  final String dateRaw;
  final bool isReversed;
  final String? description;
  final String? categoryId;
  final String? reversalOfId;
  final String? transferId;
  final String? counterpartAccountId;

  bool get canReverse => type.isReversible && !isReversed;

  /// A transfer is reversed as a whole (both legs together), never one leg at a time.
  bool get canReverseTransfer =>
      (type == TransactionType.transferIn ||
          type == TransactionType.transferOut) &&
      transferId != null &&
      !isReversed;

  factory LedgerEntry.fromRow(Map<String, dynamic> row) {
    final raw = row['transaction_date'] as String;
    return LedgerEntry(
      id: row['id'] as String,
      accountId: row['account_id'] as String,
      type: TransactionType.fromDb(row['transaction_type'] as String?),
      amount: Money(_asInt(row['amount'])),
      signedAmount: Money(_asInt(row['signed_amount'])),
      date: DateTime.parse(raw).toLocal(),
      dateRaw: raw,
      isReversed: row['is_reversed'] as bool? ?? false,
      description: row['description'] as String?,
      categoryId: row['category_id'] as String?,
      reversalOfId: row['reversal_of_id'] as String?,
      transferId: row['transfer_id'] as String?,
      counterpartAccountId: row['counterpart_account_id'] as String?,
    );
  }

  static int _asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value) ?? num.parse(value).toInt();
    return 0;
  }
}

/// Position in the activity list: entries are ordered by date then id, newest first.
class LedgerCursor {
  const LedgerCursor({required this.dateRaw, required this.id});

  final String dateRaw;
  final String id;

  factory LedgerCursor.after(LedgerEntry last) =>
      LedgerCursor(dateRaw: last.dateRaw, id: last.id);
}

class LedgerPage {
  const LedgerPage({required this.entries, required this.hasMore});

  final List<LedgerEntry> entries;
  final bool hasMore;

  LedgerCursor? get nextCursor =>
      entries.isEmpty ? null : LedgerCursor.after(entries.last);
}

enum CategoryKind { income, expense }

class Category {
  const Category({required this.id, required this.name, required this.kind});

  final String id;
  final String name;
  final CategoryKind kind;

  factory Category.fromRow(Map<String, dynamic> row) => Category(
    id: row['id'] as String,
    name: row['name'] as String,
    kind: row['category_type'] == 'income'
        ? CategoryKind.income
        : CategoryKind.expense,
  );
}
