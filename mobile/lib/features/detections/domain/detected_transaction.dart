import '../../../shared/money/money.dart';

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
  });

  final String id;
  final Money amount;
  final bool isIncoming;
  final String? counterparty;
  final DateTime detectedAt;
  final DetectionStatus status;
  final String? transactionId;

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
}
