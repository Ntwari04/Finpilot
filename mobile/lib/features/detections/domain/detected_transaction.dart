import '../../../shared/money/money.dart';
import '../../accounts/domain/account.dart';

/// Who sent the message an item was read from, and the kind of account it usually belongs to.
enum DetectionSource {
  mMoney('m_money', 'M-Money', AccountType.mobileMoney),
  bk('bk', 'BK', AccountType.bank),
  rnit('rnit', 'RNIT', AccountType.investment);

  const DetectionSource(this.dbValue, this.label, this.accountType);

  final String dbValue;
  final String label;
  final AccountType accountType;

  static DetectionSource? fromDb(String? value) =>
      DetectionSource.values.where((s) => s.dbValue == value).firstOrNull;
}

/// Whether messages can be forwarded at all, and whether this person has a private key for it.
class MessageKeyStatus {
  const MessageKeyStatus({
    required this.enabled,
    this.createdAt,
    this.lastUsedAt,
  });

  final bool enabled;
  final DateTime? createdAt;
  final DateTime? lastUsedAt;

  factory MessageKeyStatus.fromJson(Map<String, dynamic> json) {
    DateTime? date(String name) => json[name] == null
        ? null
        : DateTime.parse(json[name] as String).toLocal();
    return MessageKeyStatus(
      enabled: json['enabled'] == true,
      createdAt: date('created_at'),
      lastUsedAt: date('last_used_at'),
    );
  }
}

enum DetectionStatus {
  pending('pending'),
  confirmed('confirmed'),
  dismissed('dismissed');

  const DetectionStatus(this.dbValue);

  final String dbValue;

  static DetectionStatus fromDb(String? value) =>
      DetectionStatus.values.firstWhere(
        (s) => s.dbValue == value,
        orElse: () => DetectionStatus.pending,
      );
}

/// A mobile-money transaction noticed on the phone and waiting for the person. It is only a proposal: it is in no
/// balance, budget or report until the person confirms it, and confirming creates one ordinary manual entry.
class DetectedTransaction {
  const DetectedTransaction({
    required this.id,
    required this.amount,
    required this.isIncoming,
    required this.counterparty,
    required this.detectedAt,
    required this.status,
    this.transactionId,
    this.source,
  });

  final String id;
  final Money amount;
  final bool isIncoming;
  final String? counterparty;
  final DateTime detectedAt;
  final DetectionStatus status;
  final String? transactionId;
  final DetectionSource? source;

  factory DetectedTransaction.fromJson(Map<String, dynamic> json) {
    final raw = json['amount'];
    return DetectedTransaction(
      id: json['id'] as String,
      amount: Money(raw is num ? raw.toInt() : int.parse('$raw')),
      isIncoming: json['direction'] == 'in',
      counterparty: json['counterparty'] as String?,
      detectedAt: DateTime.parse(json['detected_at'] as String).toLocal(),
      status: DetectionStatus.fromDb(json['status'] as String?),
      transactionId: json['transaction_id'] as String?,
      source: DetectionSource.fromDb(json['source'] as String?),
    );
  }
}

abstract class DetectionsRepository {
  Future<List<DetectedTransaction>> list(DetectionStatus status);

  /// Posts one ordinary manual entry for the item, in the account the person chose. Repeating the same
  /// [operationId] never posts twice.
  Future<void> confirm({
    required String id,
    required String operationId,
    required String accountId,
    String? categoryId,
  });

  /// Dismissing changes nothing in the ledger.
  Future<void> dismiss(String id);

  Future<MessageKeyStatus> keyStatus();

  /// Makes a new private key, replacing any earlier one. It can only be shown this once.
  Future<String> createKey();

  /// Stops accepting forwarded messages.
  Future<void> revokeKey();
}
