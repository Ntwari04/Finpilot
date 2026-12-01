import '../../../shared/money/money.dart';

/// What a reconciliation would do, computed by the database without writing anything.
class ReconciliationPreview {
  const ReconciliationPreview({
    required this.calculated,
    required this.observed,
    required this.difference,
  });

  /// The balance FinPilot has calculated from the ledger.
  final Money calculated;

  /// The balance the person says the account really has.
  final Money observed;

  /// observed - calculated. Positive means the ledger is missing money that is really there.
  final Money difference;

  bool get willAdjust => difference.amount != 0;

  factory ReconciliationPreview.fromRow(Map<String, dynamic> row) =>
      ReconciliationPreview(
        calculated: Money(_asInt(row['calculated_balance'])),
        observed: Money(_asInt(row['observed_balance'])),
        difference: Money(_asInt(row['difference'])),
      );
}

enum ReconciliationStatus { reconciled, adjusted, reviewRequired, failed }

/// One completed check of an account, kept as history.
class ReconciliationRun {
  const ReconciliationRun({
    required this.id,
    required this.calculated,
    required this.observed,
    required this.difference,
    required this.status,
    required this.source,
    required this.createdAt,
    this.sourceReference,
  });

  final String id;
  final Money calculated;
  final Money observed;
  final Money difference;
  final ReconciliationStatus status;
  final String source;
  final String? sourceReference;
  final DateTime createdAt;

  factory ReconciliationRun.fromRow(Map<String, dynamic> row) =>
      ReconciliationRun(
        id: row['id'] as String,
        calculated: Money(_asInt(row['calculated_balance'])),
        observed: Money(_asInt(row['observed_balance'])),
        difference: Money(_asInt(row['difference'])),
        status: switch (row['status']) {
          'reconciled' => ReconciliationStatus.reconciled,
          'adjusted' => ReconciliationStatus.adjusted,
          'review_required' => ReconciliationStatus.reviewRequired,
          _ => ReconciliationStatus.failed,
        },
        source: (row['source'] as String?) ?? '',
        sourceReference: row['source_reference'] as String?,
        createdAt: DateTime.parse(row['created_at'] as String).toLocal(),
      );

  /// Plain-language name for where the balance came from.
  String get sourceLabel => switch (source) {
    'user_verified' => 'Checked by you',
    'csv_statement' => 'Statement file',
    'provider_api' => 'Connected provider',
    _ => 'Other',
  };
}

int _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? num.parse(value).toInt();
  return 0;
}

abstract class ReconciliationRepository {
  /// Compares the ledger balance with [observed]. Read-only.
  Future<ReconciliationPreview> preview({
    required String accountId,
    required Money observed,
  });

  /// Records the check. [expectedCalculated] is the calculated balance the person was shown; if the ledger
  /// has changed since, nothing is recorded and the call fails with a balance-changed failure.
  Future<void> confirm({
    required String operationId,
    required String accountId,
    required Money observed,
    required Money expectedCalculated,
    String? reference,
  });

  /// Past checks of an account, newest first.
  Future<List<ReconciliationRun>> history(String accountId);
}
