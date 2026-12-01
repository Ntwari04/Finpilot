import '../../../shared/money/money.dart';
import '../../transactions/domain/ledger.dart';

enum OutboxKind { post, transfer }

/// Where an entry is in its life on the phone. Entries that have been sent are removed, not kept.
enum OutboxState {
  /// Waiting to be sent (possibly after a failed attempt, with a time for the next try).
  queued,

  /// A send is in progress right now. Never saved to disk: if the app stops mid-send the entry comes back
  /// as queued, and the server's operation id makes the repeat safe.
  syncing,

  /// Gave up retrying automatically after repeated connection problems. The person can retry.
  failed,

  /// The server refused it (archived account, invalid details, read-only account ...). Retrying the same
  /// thing will not help, so the person decides: retry later or discard.
  needsReview,
}

/// How long to wait before the next automatic attempt, after [attempts] failed attempts (1 or more):
/// 5 s, 10 s, 20 s ... doubling, never more than 15 minutes.
Duration backoffFor(int attempts) {
  final n = attempts < 1 ? 1 : attempts;
  final seconds = 5 * (1 << (n - 1).clamp(0, 20));
  const cap = 15 * 60;
  return Duration(seconds: seconds > cap ? cap : seconds);
}

/// One transaction or transfer recorded on the phone and waiting to be sent.
///
/// [id] is the operation id sent to the server. It is generated once, when the person saves the entry, and
/// never changes, so however many times (or on however many launches) the entry is sent, the server records
/// it once.
class OutboxItem {
  const OutboxItem({
    required this.id,
    required this.userId,
    required this.kind,
    required this.accountId,
    required this.amount,
    required this.date,
    required this.createdAt,
    this.toAccountId,
    this.type,
    this.description,
    this.categoryId,
    this.state = OutboxState.queued,
    this.attempts = 0,
    this.nextAttemptAt,
    this.message,
  });

  factory OutboxItem.post({
    required String id,
    required String userId,
    required String accountId,
    required Money amount,
    required TransactionType type,
    required DateTime date,
    required DateTime createdAt,
    String? description,
    String? categoryId,
  }) => OutboxItem(
    id: id,
    userId: userId,
    kind: OutboxKind.post,
    accountId: accountId,
    amount: amount,
    type: type,
    date: date.toUtc(),
    createdAt: createdAt.toUtc(),
    description: description,
    categoryId: categoryId,
  );

  factory OutboxItem.transfer({
    required String id,
    required String userId,
    required String fromAccountId,
    required String toAccountId,
    required Money amount,
    required DateTime date,
    required DateTime createdAt,
    String? description,
  }) => OutboxItem(
    id: id,
    userId: userId,
    kind: OutboxKind.transfer,
    accountId: fromAccountId,
    toAccountId: toAccountId,
    amount: amount,
    date: date.toUtc(),
    createdAt: createdAt.toUtc(),
    description: description,
  );

  final String id;
  final String userId;
  final OutboxKind kind;

  /// The account the entry belongs to; for a transfer, the account the money leaves.
  final String accountId;
  final String? toAccountId;
  final Money amount;

  /// For [OutboxKind.post] only.
  final TransactionType? type;
  final String? description;
  final String? categoryId;

  /// When the transaction happened (UTC), as the person entered it.
  final DateTime date;

  /// When it was saved on the phone (UTC); entries are sent in this order.
  final DateTime createdAt;

  final OutboxState state;

  /// Consecutive failed attempts that count towards giving up.
  final int attempts;
  final DateTime? nextAttemptAt;

  /// Plain-language reason for the last failure, safe to show.
  final String? message;

  bool involves(String accountId) =>
      this.accountId == accountId || toAccountId == accountId;

  /// The effect on [accountId]'s balance once sent, for showing the entry in a "not sent yet" list. Only a
  /// display hint: balances themselves always come from the server.
  Money displayEffectOn(String accountId) {
    if (kind == OutboxKind.transfer) {
      if (this.accountId == accountId) return Money(-amount.amount);
      return amount;
    }
    switch (type) {
      case TransactionType.income:
      case TransactionType.refund:
      case TransactionType.interest:
        return amount;
      default:
        return Money(-amount.amount);
    }
  }

  OutboxItem copyWith({
    OutboxState? state,
    int? attempts,
    DateTime? nextAttemptAt,
    bool clearNextAttempt = false,
    String? message,
    bool clearMessage = false,
  }) => OutboxItem(
    id: id,
    userId: userId,
    kind: kind,
    accountId: accountId,
    toAccountId: toAccountId,
    amount: amount,
    type: type,
    description: description,
    categoryId: categoryId,
    date: date,
    createdAt: createdAt,
    state: state ?? this.state,
    attempts: attempts ?? this.attempts,
    nextAttemptAt: clearNextAttempt
        ? null
        : (nextAttemptAt ?? this.nextAttemptAt),
    message: clearMessage ? null : (message ?? this.message),
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'userId': userId,
    'kind': kind.name,
    'accountId': accountId,
    'toAccountId': toAccountId,
    'amount': amount.amount,
    'type': type?.dbValue,
    'description': description,
    'categoryId': categoryId,
    'date': date.toIso8601String(),
    'createdAt': createdAt.toIso8601String(),
    // "syncing" is never saved: after a restart the entry is simply queued again.
    'state': (state == OutboxState.syncing ? OutboxState.queued : state).name,
    'attempts': attempts,
    'nextAttemptAt': nextAttemptAt?.toIso8601String(),
    'message': message,
  };

  /// Throws [FormatException] if the data is not a valid entry.
  factory OutboxItem.fromJson(Map<String, dynamic> json) {
    try {
      final kind = OutboxKind.values.byName(json['kind'] as String);
      final typeValue = json['type'] as String?;
      return OutboxItem(
        id: json['id'] as String,
        userId: json['userId'] as String,
        kind: kind,
        accountId: json['accountId'] as String,
        toAccountId: json['toAccountId'] as String?,
        amount: Money(json['amount'] as int),
        type: typeValue == null ? null : TransactionType.fromDb(typeValue),
        description: json['description'] as String?,
        categoryId: json['categoryId'] as String?,
        date: DateTime.parse(json['date'] as String).toUtc(),
        createdAt: DateTime.parse(json['createdAt'] as String).toUtc(),
        state: OutboxState.values.byName(json['state'] as String),
        attempts: json['attempts'] as int? ?? 0,
        nextAttemptAt: json['nextAttemptAt'] == null
            ? null
            : DateTime.parse(json['nextAttemptAt'] as String).toUtc(),
        message: json['message'] as String?,
      );
    } on FormatException {
      rethrow;
    } catch (e) {
      throw FormatException('Invalid outbox entry: $e');
    }
  }
}
